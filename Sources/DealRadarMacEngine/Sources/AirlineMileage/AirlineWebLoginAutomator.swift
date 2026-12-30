import DealRadarCore
import Foundation

public enum AirlineAutoFillStepStatus: String, Equatable, Sendable {
    case submitted
    case switchedToPasswordTab = "switched_to_password_tab"
    case openedLoginEntry = "opened_login_entry"
    case captchaRequired = "captcha_required"
    case waitingForForm = "waiting_for_form"
    case manualRequired = "manual_required"
}

public enum AirlineLoginPageState: Equatable, Sendable {
    case pending
    case captcha
    case smsCode
    case error(String)
}

public struct AirlineSMSVerificationCodeMatch: Equatable, Sendable {
    public let code: String
    public let sender: String
    public let receivedAt: Date

    public init(code: String, sender: String, receivedAt: Date) {
        self.code = code
        self.sender = sender
        self.receivedAt = receivedAt
    }
}

/// Deterministic JavaScript automation and SMS OTP extraction helpers for driving official
/// airline web login forms from the native macOS login sheet and silent background re-auth runner.
public enum AirlineWebLoginAutomator {
    private static func jsonLiteral(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let encoded = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return encoded
    }

    /// Generates a React/Vue/jQuery-safe DOM autofill script that locates the airline portal's account &
    /// password fields across top-level document and same-origin iframes (handling fake password placeholders
    /// like Hainan `#login_pwd_p`, `<label>` tab switches like Spring `#J_AccPwdLogin`, `input[type="button"]`
    /// submits like Shenzhen `#loginButton`, portal login entry buttons like China Eastern, and inline image
    /// CAPTCHAs like Hainan `#validCode`), ticks "keep login" & privacy agreement checkboxes, and submits.
    public static func makeAutoFillScript(
        issuerName: String,
        username: String,
        password: String
    ) -> String {
        let userLit = jsonLiteral(username)
        let passLit = jsonLiteral(password)
        return """
        (function() {
          const USERNAME = \(userLit);
          const PASSWORD = \(passLit);

          function isVisible(el) {
            if (!el) return false;
            const win = (el.ownerDocument && el.ownerDocument.defaultView) || window;
            const style = win.getComputedStyle(el);
            if (!style || style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') === 0) {
              return false;
            }
            const rect = el.getBoundingClientRect();
            return rect.width > 4 && rect.height > 4;
          }

          function getSearchDocuments() {
            const docs = [document];
            const frames = Array.from(document.querySelectorAll('iframe'));
            for (const frame of frames) {
              if (!isVisible(frame)) continue;
              try {
                if (frame.contentDocument && frame.contentDocument.body) {
                  docs.push(frame.contentDocument);
                }
              } catch (e) {}
            }
            return docs;
          }

          function hasCrossOriginLoginIframe() {
            const frames = Array.from(document.querySelectorAll('iframe'));
            for (const frame of frames) {
              if (!isVisible(frame)) continue;
              const rect = frame.getBoundingClientRect();
              if (rect.width < 220 || rect.height < 180) continue;
              let accessible = false;
              try {
                accessible = !!(frame.contentDocument && frame.contentDocument.body);
              } catch (e) {
                accessible = false;
              }
              if (!accessible) {
                const src = ((frame.getAttribute('src') || '') + ' ' + (frame.className || '') + ' ' + (frame.id || '')).toLowerCase();
                if (/(login|sso|auth|passport|ifream|csair|ceair|xiamen|cathay)/.test(src)) {
                  return true;
                }
              }
            }
            return false;
          }

          function setNativeInputValue(input, value) {
            const win = (input.ownerDocument && input.ownerDocument.defaultView) || window;
            const proto = win.HTMLInputElement && win.HTMLInputElement.prototype;
            const setter = proto && Object.getOwnPropertyDescriptor(proto, 'value') && Object.getOwnPropertyDescriptor(proto, 'value').set;
            input.focus();
            if (setter) {
              setter.call(input, value);
            } else {
              input.value = value;
            }
            input.dispatchEvent(new Event('input', { bubbles: true }));
            input.dispatchEvent(new Event('change', { bubbles: true }));
            input.dispatchEvent(new Event('blur', { bubbles: true }));
          }

          function revealPlaceholderPasswordInputs(doc) {
            const fakePwd = doc.querySelector('#login_pwd_p');
            const realPwd = doc.querySelector('#login_pwd');
            if (fakePwd && realPwd && isVisible(fakePwd) && !isVisible(realPwd)) {
              fakePwd.focus();
              fakePwd.click();
              if (!isVisible(realPwd)) {
                fakePwd.style.display = 'none';
                realPwd.style.display = 'inline-block';
              }
            }
            const allHiddenPwds = Array.from(doc.querySelectorAll('input[type="password"]')).filter(el => !isVisible(el) && !el.disabled);
            for (const hiddenPwd of allHiddenPwds) {
              const parent = hiddenPwd.parentElement;
              if (!parent) continue;
              const decoy = Array.from(parent.querySelectorAll('input[type="text"]')).find(el => {
                if (!isVisible(el)) return false;
                const val = (el.value || el.placeholder || '').replace(/\\s+/g, '');
                const idHint = ((el.id || '') + ' ' + (el.name || '')).toLowerCase();
                return val === '密码' || val === '请输入密码' || /pwd_p|password.*placeholder/i.test(idHint);
              });
              if (decoy) {
                decoy.focus();
                decoy.click();
                if (!isVisible(hiddenPwd)) {
                  decoy.style.display = 'none';
                  hiddenPwd.style.display = 'inline-block';
                }
              }
            }
          }

          function findVisibleInputs(doc) {
            return Array.from(doc.querySelectorAll('input')).filter(el => isVisible(el) && !el.disabled && !el.readOnly);
          }

          const docs = getSearchDocuments();
          let activeDoc = null;
          let passInput = null;
          let visibleInputs = [];
          let totalVisibleInputs = 0;

          for (const doc of docs) {
            revealPlaceholderPasswordInputs(doc);
            const inputs = findVisibleInputs(doc);
            totalVisibleInputs += inputs.length;
            const foundPass = inputs.find(el => (el.type || '').toLowerCase() === 'password');
            if (foundPass) {
              activeDoc = doc;
              passInput = foundPass;
              visibleInputs = inputs;
              break;
            }
          }

          function pickDeepestMatch(doc, selector, predicate) {
            const matches = Array.from(doc.querySelectorAll(selector)).filter(el => isVisible(el) && predicate(el));
            if (matches.length === 0) return null;
            return matches.find(el => !matches.some(other => other !== el && el.contains(other))) || matches[matches.length - 1];
          }

          // If no password input is visible yet, switch from SMS/QR tab to password tab (including `<label>` like Spring Air
          // and Element Plus `#tab-member` "会员登录" tabs like China Southern while strictly excluding "动态密码登录").
          if (!passInput) {
            for (const doc of docs) {
              const pwdTab = pickDeepestMatch(doc, 'button, a, label, span, li, div', el => {
                const t = (el.innerText || el.textContent || '').replace(/\\s+/g, '');
                if (t.length < 2 || t.length > 14) return false;
                if (/(动态密码|短信|手机验证|验证码|忘记|修改|重置|设置|返回短信)/.test(t)) return false;
                const cls = (el.className || '').toString().toLowerCase();
                if (cls.includes('is-active') || cls.includes('active')) return false;
                if (/(账号密码登录|会员密码登录|密码登录|普通登录|密码登陆|PasswordLogin)/i.test(t)) {
                  return true;
                }
                const isTabEl = el.id === 'tab-member'
                  || el.getAttribute('role') === 'tab'
                  || cls.includes('tab');
                if (isTabEl && /^(会员登录|账号登录|卡号登录|密码登录)$/i.test(t)) {
                  return true;
                }
                return false;
              });
              if (pwdTab) {
                pwdTab.click();
                return JSON.stringify({ status: 'switched_to_password_tab' });
              }
            }

            // If an SMS-only login form (e.g. Sichuan Airlines `login.do`) is already visible without any password tab,
            // hand off to interactive login rather than mistaking the SMS form's submit button for a portal login entry.
            const hasVisibleSMSLoginForm = docs.some(doc =>
              findVisibleInputs(doc).some(el => {
                const hint = ((el.placeholder || '') + ' ' + (el.name || '') + ' ' + (el.id || '')).toLowerCase();
                return /(短信验证码|手机验证码|动态密码|checkcode|smscode|dynamicpwd|otp)/i.test(hint);
              })
            );
            if (hasVisibleSMSLoginForm) {
              return JSON.stringify({ status: 'manual_required' });
            }

            // If we are on a public portal homepage (e.g. China Eastern / China Southern / ANA) without an inline login form,
            // click the visible top-bar login entry link/button to enter the official SSO page or login modal.
            // Skip this fallback when already on a dedicated sign-in page (e.g. Cathay `sign-in.html` two-step identifier
            // page) and ignore non-clickable heading `<div>`/`<span>` labels whose text happens to be "登录".
            const alreadyOnSignInPage = /(sign-in|signin|login|oauth2\\/authorize)/i.test(location.pathname || '');
            if (!alreadyOnSignInPage) {
              for (const doc of docs) {
                const loginEntry = pickDeepestMatch(doc, 'a, button, label, span, li, div', el => {
                  const t = (el.innerText || el.textContent || '').replace(/\\s+/g, '');
                  if (t.length < 2 || t.length > 10) return false;
                  if (!/^(登录|请登录|你好，请登录|立即登录|会员登录|登录\\/注册|SignIn|LogIn)$/i.test(t)) return false;
                  if (['A', 'BUTTON', 'LABEL'].includes(el.tagName) || el.getAttribute('role') === 'button') return true;
                  const win = (el.ownerDocument && el.ownerDocument.defaultView) || window;
                  const st = win.getComputedStyle(el);
                  return !!(st && st.cursor === 'pointer');
                });
                if (loginEntry) {
                  loginEntry.click();
                  return JSON.stringify({ status: 'opened_login_entry' });
                }
              }
            }

            if (hasCrossOriginLoginIframe()) {
              return JSON.stringify({ status: 'manual_required' });
            }
            return JSON.stringify({ status: totalVisibleInputs === 0 ? 'waiting_for_form' : 'manual_required' });
          }

          const passContainer = passInput.closest('form, #login_div_st, [data-target-name="account-login"], [class*="login"], [class*="form"]') || activeDoc.body;

          function isAccountCandidate(el) {
            if (el === passInput) return false;
            const type = (el.type || 'text').toLowerCase();
            if (!['text', 'tel', 'email', 'number', ''].includes(type)) return false;
            const hint = ((el.placeholder || '') + ' ' + (el.name || '') + ' ' + (el.id || '') + ' ' + (el.className || '') + ' ' + (el.getAttribute('aria-label') || '') + ' ' + (el.value || '')).toLowerCase();
            if (/(search|keyword|query|关键字|搜索|站内|search_pt|input_search|promotion|promo|coupon|促销|优惠码)/i.test(hint)) {
              return false;
            }
            if (/(验证码|图形验证码|动态码|verify|captcha|validcode|smscode|dynamicpwd|otp)/i.test(hint)
                && !/(卡号|会员|手机|account|user|phone|email|card|loginname)/i.test(hint)) {
              return false;
            }
            return true;
          }

          const scopedInputs = Array.from(passContainer.querySelectorAll('input')).filter(el => isVisible(el) && !el.disabled && !el.readOnly);
          const accountInput = scopedInputs.find(isAccountCandidate) || visibleInputs.find(isAccountCandidate);

          if (!accountInput) {
            return JSON.stringify({ status: 'waiting_for_form' });
          }

          let didMutateForm = false;
          const normAccountVal = (accountInput.value || '').replace(/[\\s-]/g, '');
          const normUsername = USERNAME.replace(/[\\s-]/g, '');
          if (normAccountVal !== normUsername) {
            setNativeInputValue(accountInput, USERNAME);
            didMutateForm = true;
          }
          if (passInput.value !== PASSWORD) {
            setNativeInputValue(passInput, PASSWORD);
            didMutateForm = true;
          }

          // Automatically check visible "keep login" and "agree to terms / privacy policy" checkboxes in the active form first.
          function tickCheckboxes(root) {
            let ticked = false;
            const checkboxes = Array.from(root.querySelectorAll('input[type="checkbox"]'));
            for (const cb of checkboxes) {
              if (cb.checked || cb.disabled || (cb.dataset && cb.dataset.dealRadarChecked === '1')) continue;
              const container = cb.closest('label') || cb.parentElement || cb;
              if (!isVisible(cb) && !isVisible(container)) continue;
              const nearby = ((container && (container.innerText || container.textContent)) || '').replace(/\\s+/g, '');
              const parentNearby = ((container && container.parentElement && (container.parentElement.innerText || container.parentElement.textContent)) || '').replace(/\\s+/g, '');
              const labelText = nearby || parentNearby;
              if (/(同意|隐私|协议|条款|保持登录|记住登录|记住账号|自动登录|agree|privacy|terms|keep)/i.test(labelText)) {
                if (cb.dataset) cb.dataset.dealRadarChecked = '1';
                if (isVisible(cb)) {
                  cb.click();
                } else if (container && isVisible(container)) {
                  container.click();
                } else {
                  cb.checked = true;
                  cb.dispatchEvent(new Event('change', { bubbles: true }));
                }
                ticked = true;
              }
            }

            // Handle custom non-native checkbox components (Air China custom checkbox, China Eastern `.privay-check`).
            const customChecks = Array.from(root.querySelectorAll(
              '[role="checkbox"], [class*="checkbox-wrapper"], [class*="agree"], .privay-check, [class*="privay-check"], [class*="privacy-check"]'
            )).filter(isVisible);
            for (const el of customChecks) {
              if (el.querySelector('input[type="checkbox"]')) continue;
              const enclosing = el.closest('label, .agreement, .checkbox-input-box');
              if (enclosing && enclosing.querySelector('input[type="checkbox"]')) continue;
              if (el.dataset && el.dataset.dealRadarChecked === '1') continue;
              const cls = (el.className || '').toString().toLowerCase();
              if (cls.includes('checked') || cls.includes('has-check') || cls.includes('active') || cls.includes('select') || el.getAttribute('aria-checked') === 'true') continue;
              const ownText = (el.innerText || el.textContent || '').replace(/\\s+/g, '');
              const box = (el.parentElement && el.parentElement.closest('.privay-box, [class*="privay"], [class*="privacy"], [class*="agree"], label')) || el.parentElement || el;
              const boxText = ((box && (box.innerText || box.textContent)) || '').replace(/\\s+/g, '');
              const text = ownText || boxText;
              if (/(我已同意|已同意|同意|隐私|协议|条款|保持登录|记住登录)/i.test(text) && text.length <= 80) {
                if (el.dataset) el.dataset.dealRadarChecked = '1';
                el.click();
                ticked = true;
              }
            }

            // Handle CSS-module custom checkboxes with hashed class names (e.g. Air China Preact login:
            // `<div style="display:inline-block"><div><div style="display:none"></div></div>保持登录状态</div>`).
            const labelBoxes = Array.from(root.querySelectorAll('div, span')).filter(el => {
              if (!isVisible(el)) return false;
              if (el.querySelector('input[type="checkbox"]')) return false;
              if (el.dataset && el.dataset.dealRadarChecked === '1') return false;
              const own = (el.innerText || el.textContent || '').replace(/\\s+/g, '');
              if (!/^(保持登录状态|记住登录状态|我已同意|已阅读并同意)$/i.test(own)) return false;
              const firstChild = el.firstElementChild;
              if (!firstChild || !isVisible(firstChild)) return false;
              const fr = firstChild.getBoundingClientRect();
              if (fr.width < 8 || fr.width > 28 || fr.height < 8 || fr.height > 28) return false;
              const hasHiddenTick = Array.from(firstChild.querySelectorAll('*')).some(ch => {
                const win = (ch.ownerDocument && ch.ownerDocument.defaultView) || window;
                return win.getComputedStyle(ch).display === 'none';
              });
              return hasHiddenTick;
            });
            for (const el of labelBoxes) {
              if (el.dataset) el.dataset.dealRadarChecked = '1';
              el.click();
              ticked = true;
            }
            return ticked;
          }
          if (tickCheckboxes(passContainer)) {
            didMutateForm = true;
          }
          if (passContainer !== activeDoc.body && tickCheckboxes(activeDoc.body)) {
            didMutateForm = true;
          }

          // If an inline image CAPTCHA input (e.g. Hainan `#validCode`, Shenzhen `#captcha`) is already visible and empty,
          // trigger the image code load (if needed) and hand off with credentials pre-filled instead of submitting an empty code.
          const inlineCaptchaInput = scopedInputs.find(el => {
            if (el === accountInput || el === passInput) return false;
            const hint = ((el.id || '') + ' ' + (el.name || '') + ' ' + (el.placeholder || '')).toLowerCase();
            if (!/(validcode|captcha|imgcode|checkcode|图形验证码|验证码)/i.test(hint)) return false;
            const val = (el.value || '').trim();
            return val.length === 0 || val === '验证码' || val === '图形验证码';
          });
          if (inlineCaptchaInput) {
            const trigger = passContainer.querySelector('#validCode_h, [onclick*="refreshCode"], [onclick*="getCaptchaCode"]');
            const img = passContainer.querySelector('#rc, #captchaImg, img[src*="captcha"], img[src*="validCode"]');
            if (trigger && isVisible(trigger) && (!img || !isVisible(img))) {
              trigger.click();
            }
            inlineCaptchaInput.focus();
            return JSON.stringify({ status: 'captcha_required' });
          }

          // Locate and click the primary login submit button (excluding header/nav/logo links like Juneyao's
          // `.h-logo a` "会员登录", ranking real `<button>` / `.submitBtn` / `.login-btn` controls above `<a>`,
          // and supporting CSS-module clickable `<div>` submit buttons like Air China's hashed-class React button).
          function findSubmitButton(root) {
            const primarySelector = 'button, input[type="submit"], input[type="button"], [class*="submitBtn"], [class*="submit-btn"], [class*="login-btn"], [class*="loginBtn"], #ctl_signIn';
            const secondarySelector = 'a, div[role="button"]';
            function matchIn(selector, textRegex, extraFilter) {
              const matches = Array.from(root.querySelectorAll(selector)).filter(el => {
                if (!isVisible(el)) return false;
                if (el.closest('header, .header, nav, [class*="logo"], [class*="header-login"]')) return false;
                if (extraFilter && !extraFilter(el)) return false;
                const t = (el.innerText || el.value || el.textContent || '').replace(/\\s+/g, '');
                if (t.length === 0 || t.length > 12) return false;
                return textRegex.test(t);
              });
              if (matches.length === 0) return null;
              const picked = matches.find(el => !matches.some(other => other !== el && el.contains(other))) || matches[matches.length - 1];
              // Unwrap container divs (e.g. Spring Air `<div class="row new-login-btn"><a id="account-submit">登录</a></div>`)
              // to their inner clickable button/anchor when present.
              if (picked && !['BUTTON', 'A', 'INPUT'].includes(picked.tagName)) {
                const inner = Array.from(picked.querySelectorAll('button, a, input[type="submit"], input[type="button"]')).find(ch => {
                  if (!isVisible(ch)) return false;
                  const ct = (ch.innerText || ch.value || ch.textContent || '').replace(/\\s+/g, '');
                  return ct.length > 0 && ct.length <= 12 && textRegex.test(ct);
                });
                if (inner) return inner;
              }
              return picked;
            }
            const exactLoginRe = /^(登录|立即登录|确认登录|登錄|Login|LogIn|SignIn)$/i;
            const memberLoginRe = /^(登录|立即登录|会员登录|确认登录|登錄|Login|LogIn|SignIn)$/i;
            const clickableDivFilter = el => {
              const win = (el.ownerDocument && el.ownerDocument.defaultView) || window;
              const style = win.getComputedStyle(el);
              const rect = el.getBoundingClientRect();
              return style && style.cursor === 'pointer' && rect.width >= 80 && rect.height >= 28;
            };
            return matchIn(primarySelector, exactLoginRe)
              || matchIn(primarySelector, memberLoginRe)
              || matchIn(secondarySelector, exactLoginRe)
              || matchIn(secondarySelector, memberLoginRe)
              || matchIn('div, span', exactLoginRe, clickableDivFilter)
              || Array.from(root.querySelectorAll('button[type="submit"], input[type="submit"]')).find(isVisible)
              || null;
          }

          const submitBtn = findSubmitButton(passContainer) || findSubmitButton(activeDoc.body);
          if (!submitBtn) {
            return JSON.stringify({ status: 'manual_required' });
          }

          // Wait one poll cycle whenever inputs/checkboxes were just mutated or Vue/React/Preact hasn't flushed
          // reactive state and button unlock yet (e.g. Air China Preact `agreeTerms`/`account` state commit,
          // China Southern Element Plus `is-disabled` unlock).
          const btnCls = (submitBtn.className || '').toString().toLowerCase();
          if (didMutateForm || submitBtn.disabled || btnCls.includes('is-disabled') || submitBtn.getAttribute('aria-disabled') === 'true') {
            return JSON.stringify({ status: 'waiting_for_form' });
          }

          submitBtn.click();
          return JSON.stringify({ status: 'submitted' });
        })();
        """
    }

    /// Inspects the active login page DOM (and same-origin iframes) for CAPTCHA modals/sliders
    /// (JDCloud, AliyunCaptcha 2.0, NetEase Yidun, Tencent tCaptcha, Geetest, inline image CAPTCHA),
    /// SMS verification prompts, or visible auth errors.
    public static let inspectPageStateScript: String = """
    (function() {
      function isVisible(el) {
        if (!el) return false;
        const win = (el.ownerDocument && el.ownerDocument.defaultView) || window;
        const style = win.getComputedStyle(el);
        if (!style || style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') === 0) {
          return false;
        }
        const rect = el.getBoundingClientRect();
        return rect.width > 8 && rect.height > 8;
      }

      function getSearchDocuments() {
        const docs = [document];
        const frames = Array.from(document.querySelectorAll('iframe'));
        for (const frame of frames) {
          if (!isVisible(frame)) continue;
          try {
            if (frame.contentDocument && frame.contentDocument.body) {
              docs.push(frame.contentDocument);
            }
          } catch (e) {}
        }
        return docs;
      }

      const docs = getSearchDocuments();

      // 1. Check visible explicit error banners FIRST (e.g. Element Plus `.el-alert--error`, China Southern `.login-form--error`,
      //    `.el-form-item__error`) so wrong-password / unregistered / multi-account messages surface immediately.
      for (const doc of docs) {
        const explicitAlerts = Array.from(doc.querySelectorAll('.el-alert--error, .login-form--error, .el-form-item__error')).filter(isVisible);
        for (const node of explicitAlerts) {
          const txt = (node.innerText || node.textContent || '').replace(/\\s+/g, ' ').trim();
          if (txt.length >= 3 && txt.length <= 140) {
            return JSON.stringify({ state: 'error', message: txt });
          }
        }
      }

      // 2. Check visible CAPTCHA / slider / inline image-captcha / risk-control overlays (JDCloud, AliyunCaptcha 2.0,
      //    NetEase Yidun, Tencent tCaptcha, Geetest, China Southern slider/inline-vcode/risk-question/multi-card).
      const captchaSelectors = [
        '#captcha_modal',
        '.captcha_drop',
        '.nc_wrapper',
        '#nc_1_wrapper',
        '#aliyunCaptcha-window-popup',
        '#aliyunCaptcha-sliding-slider',
        '[id^="aliyunCaptcha"]',
        '[class*="aliyunCaptcha"]',
        '.yidun_modal',
        '.yidun_popup',
        '.tcaptcha-transform',
        '#tcaptcha_transform_dy',
        'iframe[src*="tcaptcha"]',
        'iframe[src*="captcha.qq.com"]',
        '.geetest_popup_box',
        '.geetest_panel',
        '.geetest_holder',
        '.geetest_widget',
        '[class*="geetest_box"]',
        '[class*="shumei"]',
        '.sm-pop-inner',
        '.slider-verify-dialog',
        '.slider-verify-wrap',
        '.risk-question-pop',
        '.csn-msg-box-mark',
        '.login-form__card-name-tips',
        '.login-form__refresh-icon',
        'iframe[src*="captcha"]',
        '[id*="captcha"][class*="modal"]',
        '[class*="captcha-modal"]',
        '[class*="slider-verify"]'
      ];
      for (const doc of docs) {
        for (const sel of captchaSelectors) {
          const nodes = doc.querySelectorAll(sel);
          for (const node of nodes) {
            if (isVisible(node)) {
              const rect = node.getBoundingClientRect();
              if (sel === '.login-form__refresh-icon' || (rect.width >= 120 && rect.height >= 40)) {
                return JSON.stringify({ state: 'captcha' });
              }
            }
          }
        }
      }

      // 3. Check general visible authentication error messages (including Element Plus `.el-message` / `.el-message-box`
      //    and CSS-module hashed error leaves such as Air China's Preact SSO validation/popover nodes).
      //    Agreement checkbox prompts and input format hints are matched ONLY inside semantic error/toast/alert
      //    elements so static agreement copy or helper text in regular leaf nodes never triggers a false error.
      const strongAuthErrorPatterns = [
        /密码(?:输入)?错误|密码与登录名不匹配|登录名有误|登录名或者?密码|用户名或者?密码|账号或者?密码|卡号或者?密码|账号密码错误|密码有误/,
        /账号不存在|账户不存在|用户不存在|会员不存在|会员已停用|尚未注册/,
        /对应多个会员账号|对应多个明珠卡号|请选择卡号登录|最大登录次数/,
        /账号已冻结|账户已冻结|账户已被锁定|账号被锁定|已被锁定|被锁定|账号锁定|账户锁定|冻结该账号|冻结4小时/,
        /验证失败|验证码错误|验证码有误|验证码已过期|验证码已超时/,
        /错误密码输入次数|格式错误.*密码|需要重新设置密码|密码格式错误|登录失败|账户异常|网络繁忙/,
        /incorrect password|invalid password|account is frozen|account does not exist/i
      ];
      const strictSemanticOnlyErrorPatterns = [
        /请先同意|请勾选.*协议|请阅读并同意|请先阅读/,
        /请输入正确的|手机号码格式/
      ];
      const allErrorPatterns = strongAuthErrorPatterns.concat(strictSemanticOnlyErrorPatterns);
      function matchErrorMessage(nodes, patterns) {
        for (const node of nodes) {
          const txt = (node.innerText || node.textContent || '').replace(/\\s+/g, ' ').trim();
          if (txt.length < 3 || txt.length > 140) continue;
          for (const re of patterns) {
            if (re.test(txt)) {
              return txt;
            }
          }
        }
        return null;
      }
      for (const doc of docs) {
        const strictSemanticNodes = Array.from(doc.querySelectorAll(
          '[role="alert"], .el-message, .el-message__content, .el-message-box__message, [class*="err"], [class*="toast"], [class*="alert"], #J_ErrorMsg'
        )).filter(isVisible);
        const strictHit = matchErrorMessage(strictSemanticNodes, allErrorPatterns);
        if (strictHit) {
          return JSON.stringify({ state: 'error', message: strictHit });
        }
        const generalSemanticNodes = Array.from(doc.querySelectorAll(
          '[class*="tip"], [class*="msg"]'
        )).filter(isVisible);
        const generalHit = matchErrorMessage(generalSemanticNodes, strongAuthErrorPatterns);
        if (generalHit) {
          return JSON.stringify({ state: 'error', message: generalHit });
        }
        const leafNodes = Array.from(doc.querySelectorAll('div, span, p')).filter(el => {
          if (!isVisible(el) || el.children.length > 1) return false;
          if (el.closest('a, button, label, header, footer, nav')) return false;
          return true;
        });
        const leafHit = matchErrorMessage(leafNodes, strongAuthErrorPatterns);
        if (leafHit) {
          return JSON.stringify({ state: 'error', message: leafHit });
        }
      }

      // 4. Check if an SMS / OTP verification code prompt is visible (standalone, MFA dialog, hashed-class fixed overlay,
      //    or China Southern `.double-verify`).
      function isInsideOverlay(el) {
        if (el.closest('[class*="modal"], [class*="dialog"], [class*="mfa"], .double-verify, [role="dialog"]')) {
          return true;
        }
        let cur = el.parentElement;
        while (cur && cur !== el.ownerDocument.body) {
          const win = (cur.ownerDocument && cur.ownerDocument.defaultView) || window;
          const st = win.getComputedStyle(cur);
          if (st && (st.position === 'fixed' || (st.position === 'absolute' && parseInt(st.zIndex || '0', 10) >= 100))) {
            return true;
          }
          cur = cur.parentElement;
        }
        return false;
      }
      for (const doc of docs) {
        const doubleVerify = doc.querySelector('.double-verify, .double-verify__form');
        if (doubleVerify && isVisible(doubleVerify)) {
          return JSON.stringify({ state: 'sms_code' });
        }
        const inputs = Array.from(doc.querySelectorAll('input')).filter(isVisible);
        const hasPassword = inputs.some(el => (el.type || '').toLowerCase() === 'password');
        const smsInput = inputs.find(el => {
          const hint = ((el.placeholder || '') + ' ' + (el.name || '') + ' ' + (el.id || '') + ' ' + (el.getAttribute('aria-label') || '')).toLowerCase();
          return /(短信验证码|6位验证码|动态码|手机验证码|验证码|verifycode|smscode|dynamicpwd|otp)/i.test(hint)
            && !/(图形验证码|validcode|imgcode)/i.test(hint);
        });
        if (smsInput && (!hasPassword || isInsideOverlay(smsInput))) {
          return JSON.stringify({ state: 'sms_code' });
        }
      }

      return JSON.stringify({ state: 'pending' });
    })();
    """

    /// Generates a React/Vue-safe script to fill a detected SMS verification code into the visible OTP input
    /// across top-level document and same-origin iframes, strictly excluding disabled/readOnly inputs,
    /// country/dial code boxes (`+86`), and graphical CAPTCHA inputs.
    public static func makeFillSMSCodeScript(code: String) -> String {
        let codeLit = jsonLiteral(code)
        return """
        (function() {
          const CODE = \(codeLit);
          function isVisible(el) {
            if (!el) return false;
            const win = (el.ownerDocument && el.ownerDocument.defaultView) || window;
            const style = win.getComputedStyle(el);
            if (!style || style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') === 0) {
              return false;
            }
            const r = el.getBoundingClientRect();
            return r.width > 4 && r.height > 4;
          }
          function isEligibleSMSInput(el) {
            if (!isVisible(el) || el.disabled || el.readOnly) return false;
            const type = (el.type || 'text').toLowerCase();
            if (!['text', 'tel', 'number', 'search', ''].includes(type)) return false;
            const val = (el.value || '').trim();
            if (val.startsWith('+')) return false;
            const placeholder = (el.placeholder || '').trim();
            if (placeholder.startsWith('+')) return false;
            const cls = (el.className || '').toString();
            const hint = (
              placeholder + ' ' +
              (el.name || '') + ' ' +
              (el.id || '') + ' ' +
              cls + ' ' +
              (el.getAttribute('aria-label') || '') + ' ' +
              (el.getAttribute('autocomplete') || '')
            ).toLowerCase();
            if (/(country[-_]?code|area[-_]?code|dial[-_]?code|nation[-_]?code|intl[-_]?code|region[-_]?code|calling[-_]?code|区号|国家码|promo(?:tion)?[-_]?code|coupon[-_]?code|zip[-_]?code|postal[-_]?code|促销|优惠码)/i.test(hint)) {
              return false;
            }
            if (/(图形验证码|图片验证码|图形码|captcha|valid[-_]?code|img[-_]?code|pic[-_]?code|verify[-_]?img|image[-_]?code|graph[-_]?code)/i.test(hint)) {
              return false;
            }
            return true;
          }
          function inputHint(el) {
            return (
              (el.placeholder || '') + ' ' +
              (el.name || '') + ' ' +
              (el.id || '') + ' ' +
              (el.getAttribute('aria-label') || '') + ' ' +
              (el.getAttribute('autocomplete') || '')
            ).toLowerCase();
          }
          const docs = [document];
          for (const frame of Array.from(document.querySelectorAll('iframe'))) {
            if (!isVisible(frame)) continue;
            try { if (frame.contentDocument && frame.contentDocument.body) docs.push(frame.contentDocument); } catch (e) {}
          }
          for (const doc of docs) {
            const inputs = Array.from(doc.querySelectorAll('input')).filter(isEligibleSMSInput);
            const target =
              inputs.find(el => {
                const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
                if (ac === 'one-time-code') return true;
                return /(短信验证码|手机验证码|动态密码|动态码|校验码|sms[-_]?code|verify[-_]?code|dynamic[-_]?pwd|check[-_]?code|one[-_]?time|otp)/i.test(inputHint(el));
              }) ||
              inputs.find(el => /(验证码|verify|sms|code)/i.test(inputHint(el)));
            if (!target) continue;
            const win = (target.ownerDocument && target.ownerDocument.defaultView) || window;
            const proto = win.HTMLInputElement && win.HTMLInputElement.prototype;
            const setter = proto && Object.getOwnPropertyDescriptor(proto, 'value') && Object.getOwnPropertyDescriptor(proto, 'value').set;
            target.focus();
            if (setter) setter.call(target, CODE); else target.value = CODE;
            target.dispatchEvent(new Event('input', { bubbles: true }));
            target.dispatchEvent(new Event('change', { bubbles: true }));
            return true;
          }
          return false;
        })();
        """
    }

    public static func parseAutoFillStepResult(_ rawJSON: String?) -> AirlineAutoFillStepStatus {
        guard let rawJSON,
              let data = rawJSON.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = dict["status"] as? String,
              let status = AirlineAutoFillStepStatus(rawValue: raw) else {
            return .waitingForForm
        }
        return status
    }

    public static func parsePageState(_ rawJSON: String?) -> AirlineLoginPageState {
        guard let rawJSON,
              let data = rawJSON.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let state = dict["state"] as? String else {
            return .pending
        }
        switch state {
        case "captcha":
            return .captcha
        case "sms_code":
            return .smsCode
        case "error":
            let msg = (dict["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .error((msg?.isEmpty == false) ? msg! : "官网返回登录失败，请检查账号或密码。")
        default:
            return .pending
        }
    }

    private static let nonOTPCodeModifiers: Set<String> = [
        "promo", "promotion", "coupon", "discount", "error", "status",
        "airport", "flight", "zip", "postal", "area", "country",
        "booking", "order", "pnr", "invite", "referral"
    ]

    /// Extracts a 4–8 digit SMS verification code when an inbound message matches the given airline.
    /// Excludes airline/bank customer-service hotlines and prioritizes digits directly following
    /// or closest to the OTP keyword across both Chinese and English templates.
    public static func extractVerificationCode(
        fromSMS text: String,
        sender: String,
        issuerName: String
    ) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let combined = "\(sender) \(trimmed)".lowercased()

        let hasOTPWord = combined.contains("验证码")
            || combined.contains("驗證碼")
            || combined.contains("动态码")
            || combined.contains("動態碼")
            || combined.contains("动态密码")
            || combined.contains("動態密碼")
            || combined.contains("校验码")
            || combined.contains("校驗碼")
            || combined.contains("verification code")
            || combined.contains("security code")
            || combined.contains("passcode")
            || combined.contains("one-time")
            || matchesIsolatedWord("otp", in: combined)
            || hasEnglishCodeValuePhrase(in: combined)
        guard hasOTPWord else { return nil }

        guard matchesAirlineSMS(combined, issuerName: issuerName) else { return nil }

        let anchors = findOTPAnchors(in: trimmed)
        guard !anchors.isEmpty else { return nil }

        let candidates = findValidDigitCandidates(in: trimmed)
        guard !candidates.isEmpty else { return nil }

        struct ScoredCandidate {
            let code: String
            let anchorStrengthRank: Int
            let tier: Int
            let distance: Int
            let offset: Int
        }

        let parentheticalRegex = try? NSRegularExpression(pattern: #"[（(][^）)]{0,24}[）)]"#, options: [])
        let directConnectorRegex = try? NSRegularExpression(
            pattern: #"^\s*[：:=\-\s]*(?:is|are|为|是|為)?\s*[：:=\-【\[「“"'\s]*$"#,
            options: [.caseInsensitive]
        )

        var best: ScoredCandidate?
        for cand in candidates {
            let candOffset = trimmed.distance(from: trimmed.startIndex, to: cand.range.lowerBound)
            for anchor in anchors {
                let strengthRank = anchor.isStrong ? 0 : 1
                let tier: Int
                let distance: Int
                if cand.range.lowerBound >= anchor.range.upperBound {
                    let between = String(trimmed[anchor.range.upperBound..<cand.range.lowerBound])
                    let betweenNSRange = NSRange(between.startIndex..<between.endIndex, in: between)
                    let stripped = parentheticalRegex?.stringByReplacingMatches(
                        in: between,
                        range: betweenNSRange,
                        withTemplate: ""
                    ) ?? between
                    let strippedNSRange = NSRange(stripped.startIndex..<stripped.endIndex, in: stripped)
                    let isDirect = directConnectorRegex?.firstMatch(in: stripped, range: strippedNSRange) != nil
                    if isDirect {
                        tier = 0
                        distance = between.count
                    } else if between.count <= 28, !between.contains(where: { ".。!！;；".contains($0) }) {
                        tier = 1
                        distance = between.count
                    } else if between.count <= 48 {
                        tier = 3
                        distance = between.count
                    } else {
                        continue
                    }
                } else if cand.range.upperBound <= anchor.range.lowerBound {
                    let between = String(trimmed[cand.range.upperBound..<anchor.range.lowerBound])
                    if between.count <= 22, !between.contains(where: { ".。!！;；".contains($0) }) {
                        tier = 2
                        distance = between.count
                    } else {
                        continue
                    }
                } else {
                    continue
                }

                let scored = ScoredCandidate(
                    code: cand.code,
                    anchorStrengthRank: strengthRank,
                    tier: tier,
                    distance: distance,
                    offset: candOffset
                )
                if let currentBest = best {
                    let currentKey = (currentBest.anchorStrengthRank, currentBest.tier, currentBest.distance, currentBest.offset)
                    let newKey = (scored.anchorStrengthRank, scored.tier, scored.distance, scored.offset)
                    if newKey < currentKey {
                        best = scored
                    }
                } else {
                    best = scored
                }
            }
        }
        return best?.code
    }

    private struct OTPAnchor {
        let range: Range<String.Index>
        let isStrong: Bool
    }

    private struct DigitCandidate {
        let code: String
        let range: Range<String.Index>
    }

    private static func matchesRegex(_ pattern: String, in text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return false
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    private static func matchesIsolatedWord(_ word: String, in text: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: word)
        return matchesRegex("(?<![a-z0-9])\(escaped)(?![a-z0-9])", in: text)
    }

    private static func hasEnglishCodeValuePhrase(in lowercased: String) -> Bool {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?:(?<![a-z0-9])([a-z0-9]+)\s+)?(?<![a-z0-9])code\s*(?:is|[:：=])\s*[0-9]{4,8}(?![0-9])"#,
            options: []
        ) else {
            return false
        }
        let range = NSRange(lowercased.startIndex..<lowercased.endIndex, in: lowercased)
        for match in regex.matches(in: lowercased, range: range) {
            if match.range(at: 1).location != NSNotFound,
               let modRange = Range(match.range(at: 1), in: lowercased),
               nonOTPCodeModifiers.contains(String(lowercased[modRange])) {
                continue
            }
            return true
        }
        return false
    }

    private static func findOTPAnchors(in text: String) -> [OTPAnchor] {
        var anchors: [OTPAnchor] = []
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)

        if let strongRegex = try? NSRegularExpression(
            pattern: #"(?:验证码|驗證碼|动态密码|動態密碼|动态码|動態碼|校验码|校驗碼|verification\s+code|security\s+code|one[- ]?time\s+(?:passcode|password|code)|passcode|(?<![a-z0-9])otp(?![a-z0-9]))"#,
            options: [.caseInsensitive]
        ) {
            for match in strongRegex.matches(in: text, range: fullRange) {
                if let range = Range(match.range, in: text) {
                    anchors.append(OTPAnchor(range: range, isStrong: true))
                }
            }
        }

        if let weakRegex = try? NSRegularExpression(
            pattern: #"(?:(?<![a-z0-9])([a-z0-9]+)\s+)?(?<![a-z0-9])(code)(?![a-z0-9])"#,
            options: [.caseInsensitive]
        ) {
            for match in weakRegex.matches(in: text, range: fullRange) {
                guard let codeRange = Range(match.range(at: 2), in: text) else { continue }
                if anchors.contains(where: { $0.range.overlaps(codeRange) }) { continue }
                if match.range(at: 1).location != NSNotFound,
                   let modRange = Range(match.range(at: 1), in: text),
                   nonOTPCodeModifiers.contains(text[modRange].lowercased()) {
                    continue
                }
                anchors.append(OTPAnchor(range: codeRange, isStrong: false))
            }
        }
        return anchors
    }

    private static func findValidDigitCandidates(in text: String) -> [DigitCandidate] {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?<![0-9])([0-9]{4,8})(?![0-9])"#,
            options: []
        ) else {
            return []
        }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var results: [DigitCandidate] = []
        for match in regex.matches(in: text, range: fullRange) {
            guard match.numberOfRanges >= 2,
                  let range = Range(match.range(at: 1), in: text) else { continue }
            let code = String(text[range])
            if isExcludedNumberCandidate(code, range: range, in: text) {
                continue
            }
            results.append(DigitCandidate(code: code, range: range))
        }
        return results
    }

    private static func isExcludedNumberCandidate(
        _ code: String,
        range: Range<String.Index>,
        in text: String
    ) -> Bool {
        // Exclude Chinese airline/bank customer-service hotlines (`955xx`, `953xx`, `400xxx`, `800xxx`).
        if matchesRegex(#"^(?:955\d{2}|953\d{2}|400\d{3,5}|800\d{3,5})$"#, in: code) {
            return true
        }

        let prefixStart = text.index(range.lowerBound, offsetBy: -14, limitedBy: text.startIndex) ?? text.startIndex
        let prefix = String(text[prefixStart..<range.lowerBound])
        let suffixEnd = text.index(range.upperBound, offsetBy: 14, limitedBy: text.endIndex) ?? text.endIndex
        let suffix = String(text[range.upperBound..<suffixEnd])

        // Exclude digits immediately preceded by customer-service / phone / card-tail labels.
        if matchesRegex(#"(?:客服|热线|熱線|电话|電話|致电|致電|拨打|撥打|详询|詳詢|hotline|tel|call)\s*[：:(\（\-]?\s*$"#, in: prefix) {
            return true
        }
        if matchesRegex(#"(?:尾号|尾號|卡号|卡號|会员号|會員號|订单号|訂單號)\s*[：:\-\s]*$"#, in: prefix) {
            return true
        }

        // Exclude segments of hyphenated 400/800 phone numbers or calendar dates (`YYYY-MM-DD` / `YYYY年`).
        if matchesRegex(#"(?:400|800)[-\s](?:\d{3,4}[-\s])?$"#, in: prefix)
            || matchesRegex(#"^[-\s]\d{3,4}[-\s]\d{3,4}"#, in: suffix) {
            return true
        }
        if matchesRegex(#"^(?:年|[-/]\d{1,2}[-/]\d{1,2})"#, in: suffix) {
            return true
        }

        // Exclude numeric amounts followed by time, mileage, or currency units.
        if matchesRegex(#"^\s*(?:分钟|分鐘|小时|小時|秒|元|公里|里程|积分|積分|(?:miles|points|minutes|mins|hours|seconds)(?![a-z]))"#, in: suffix) {
            return true
        }

        return false
    }

    private static func matchesAirlineSMS(_ combinedLowercased: String, issuerName: String) -> Bool {
        let canonical = IssuerRegistry.canonicalName(for: issuerName)
        let key = IssuerRegistry.canonicalKey(for: canonical)
        if key == "ana" {
            let explicitPhrases = ["全日空", "all nippon", "ana mileage", "ana.co.jp"]
            if explicitPhrases.contains(where: { combinedLowercased.contains($0) }) {
                return true
            }
            return matchesIsolatedWord("ana", in: combinedLowercased)
                || matchesIsolatedWord("amc", in: combinedLowercased)
        }
        let keywords = airlineSMSKeywords(for: issuerName)
        return keywords.contains(where: { combinedLowercased.contains($0) })
    }

    private static func airlineSMSKeywords(for issuerName: String) -> [String] {
        let canonical = IssuerRegistry.canonicalName(for: issuerName)
        let key = IssuerRegistry.canonicalKey(for: canonical)
        switch key {
        case "airchina":
            return ["国航", "凤凰知音", "中国国际航空", "air china", "airchina", "95583"]
        case "ceair":
            return ["东航", "东方航空", "东方万里行", "ceair", "95530"]
        case "csair":
            return ["南航", "南方航空", "明珠", "csair", "95539"]
        case "hnair":
            return ["海航", "海南航空", "金鹏", "hnair", "95339"]
        case "xiamenair":
            return ["厦航", "厦门航空", "白鹭", "xiamenair", "95557"]
        case "juneyaoair":
            return ["吉祥航空", "如意俱乐部", "juneyao", "95520"]
        case "shenzhenair":
            return ["深航", "深圳航空", "shenzhenair", "95361", "凤凰知音"]
        case "sichuanair":
            return ["川航", "四川航空", "金熊猫", "sichuanair", "95378"]
        case "springair":
            return ["春秋航空", "绿翼", "ch.com", "95524"]
        case "cathaypacific":
            return ["国泰", "國泰", "亚洲万里通", "亞洲萬里通", "cathay", "asia miles"]
        case "ana":
            return ["全日空", "all nippon", "ana mileage", "amc"]
        default:
            return [canonical.lowercased()]
        }
    }
}
