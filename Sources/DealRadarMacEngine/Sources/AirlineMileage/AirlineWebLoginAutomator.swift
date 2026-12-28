import DealRadarCore
import Foundation

public enum AirlineAutoFillStepStatus: String, Equatable, Sendable {
    case submitted
    case switchedToPasswordTab = "switched_to_password_tab"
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

    /// Generates a React/Vue-safe DOM autofill script that locates the airline portal's account &
    /// password fields (switching to the password tab if needed), ticks "keep login" & privacy
    /// agreement checkboxes, and clicks the login submit button.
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
            const style = window.getComputedStyle(el);
            if (!style || style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') === 0) {
              return false;
            }
            const rect = el.getBoundingClientRect();
            return rect.width > 4 && rect.height > 4;
          }

          function setNativeInputValue(input, value) {
            const proto = window.HTMLInputElement && window.HTMLInputElement.prototype;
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

          function findVisibleInputs() {
            return Array.from(document.querySelectorAll('input')).filter(el => isVisible(el) && !el.disabled && !el.readOnly);
          }

          const inputs = findVisibleInputs();
          const passInput = inputs.find(el => (el.type || '').toLowerCase() === 'password');

          // If no password input is visible yet, try switching from SMS/QR tab to the password-login tab.
          if (!passInput) {
            const tabCandidates = Array.from(document.querySelectorAll('button, a, div, span, li')).filter(isVisible);
            const pwdTab = tabCandidates.find(el => {
              const t = (el.innerText || el.textContent || '').replace(/\\s+/g, '');
              if (t.length < 2 || t.length > 14) return false;
              return /(账号密码登录|密码登录|普通登录|会员登录|密码登陆|PasswordLogin|MemberLogin)/i.test(t)
                && !/(忘记|修改|重置|设置)/.test(t);
            });
            if (pwdTab) {
              pwdTab.click();
              return JSON.stringify({ status: 'switched_to_password_tab' });
            }
            return JSON.stringify({ status: inputs.length === 0 ? 'waiting_for_form' : 'manual_required' });
          }

          const accountInput = inputs.find(el => {
            if (el === passInput) return false;
            const type = (el.type || 'text').toLowerCase();
            if (!['text', 'tel', 'email', 'number', 'search', ''].includes(type)) return false;
            const hint = ((el.placeholder || '') + ' ' + (el.name || '') + ' ' + (el.id || '') + ' ' + (el.getAttribute('aria-label') || '')).toLowerCase();
            if (/(验证码|verify|captcha|code|sms)/.test(hint) && !/(卡号|会员|手机|account|user|phone|email|card)/.test(hint)) {
              return false;
            }
            return true;
          });

          if (!accountInput) {
            return JSON.stringify({ status: 'waiting_for_form' });
          }

          setNativeInputValue(accountInput, USERNAME);
          setNativeInputValue(passInput, PASSWORD);

          // Automatically check "keep login" and "agree to terms / privacy policy" checkboxes.
          const checkboxes = Array.from(document.querySelectorAll('input[type="checkbox"]'));
          for (const cb of checkboxes) {
            if (cb.checked || cb.disabled) continue;
            const container = cb.closest('label') || cb.parentElement || cb;
            const nearby = ((container && (container.innerText || container.textContent)) || '').replace(/\\s+/g, '');
            const parentNearby = ((container && container.parentElement && (container.parentElement.innerText || container.parentElement.textContent)) || '').replace(/\\s+/g, '');
            const labelText = nearby || parentNearby;
            if (/(同意|隐私|协议|条款|保持登录|记住登录|自动登录|agree|privacy|terms|keep)/i.test(labelText)) {
              if (isVisible(cb)) {
                cb.click();
              } else if (container && isVisible(container)) {
                container.click();
              } else {
                cb.checked = true;
                cb.dispatchEvent(new Event('change', { bubbles: true }));
              }
            }
          }

          // Also handle custom non-native checkbox wrappers (e.g. Air China custom checkbox component).
          const customChecks = Array.from(document.querySelectorAll('[role="checkbox"], [class*="checkbox-wrapper"], [class*="agree"]')).filter(isVisible);
          for (const el of customChecks) {
            if (el.querySelector('input[type="checkbox"]')) continue;
            const cls = (el.className || '').toString().toLowerCase();
            if (cls.includes('checked') || el.getAttribute('aria-checked') === 'true') continue;
            const text = (el.innerText || el.textContent || '').replace(/\\s+/g, '');
            if (/(我已同意|同意|隐私条款|保持登录|记住登录)/i.test(text) && text.length <= 60) {
              el.click();
            }
          }

          // Locate and click the primary login submit button.
          const buttons = Array.from(document.querySelectorAll('button, input[type="submit"], a, div[role="button"]')).filter(isVisible);
          let submitBtn = buttons.find(el => {
            const t = (el.innerText || el.value || el.textContent || '').replace(/\\s+/g, '');
            if (t.length === 0 || t.length > 12) return false;
            return /^(登录|立即登录|会员登录|确认登录|登錄|Login|LogIn|SignIn)$/i.test(t);
          });
          if (!submitBtn) {
            submitBtn = buttons.find(el => (el.type || '').toLowerCase() === 'submit');
          }
          if (!submitBtn) {
            return JSON.stringify({ status: 'manual_required' });
          }

          submitBtn.click();
          return JSON.stringify({ status: 'submitted' });
        })();
        """
    }

    /// Inspects the active login page DOM for CAPTCHA modals, SMS verification prompts, or visible auth errors.
    public static let inspectPageStateScript: String = """
    (function() {
      function isVisible(el) {
        if (!el) return false;
        const style = window.getComputedStyle(el);
        if (!style || style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') === 0) {
          return false;
        }
        const rect = el.getBoundingClientRect();
        return rect.width > 32 && rect.height > 20;
      }

      // 1. Check visible CAPTCHA / slider overlays (JDCloud, Aliyun, NetEase Yidun, Tencent, generic iframe).
      const captchaSelectors = [
        '#captcha_modal',
        '.captcha_drop',
        '.nc_wrapper',
        '.yidun_modal',
        '.yidun_popup',
        '.tcaptcha-transform',
        '#tcaptcha_transform_dy',
        '.geetest_popup_box',
        'iframe[src*="captcha"]',
        'iframe[src*="tcaptcha"]',
        '[id*="captcha"][class*="modal"]',
        '[class*="captcha-modal"]',
        '[class*="slider-verify"]'
      ];
      for (const sel of captchaSelectors) {
        const nodes = document.querySelectorAll(sel);
        for (const node of nodes) {
          if (isVisible(node)) {
            const rect = node.getBoundingClientRect();
            if (rect.width >= 120 && rect.height >= 60) {
              return JSON.stringify({ state: 'captcha' });
            }
          }
        }
      }

      // 2. Check visible authentication error messages.
      const errorPatterns = [
        /密码错误|登录名或密码|用户名或密码|账号或密码|卡号或密码/,
        /账号不存在|用户不存在|会员不存在/,
        /账号已冻结|账户已冻结|账户已被锁定|账号被锁定|锁定/,
        /请先同意|请勾选.*协议|请阅读并同意/,
        /验证失败|验证码错误|验证码已过期/,
        /密码格式错误|请输入正确的|登录失败/,
        /incorrect password|invalid password|account is frozen|account does not exist/i
      ];
      const textNodes = Array.from(document.querySelectorAll('[class*="err"], [class*="error"], [class*="tip"], [class*="toast"], [class*="alert"], [class*="msg"], [role="alert"]')).filter(isVisible);
      for (const node of textNodes) {
        const txt = (node.innerText || node.textContent || '').replace(/\\s+/g, ' ').trim();
        if (txt.length < 3 || txt.length > 140) continue;
        for (const re of errorPatterns) {
          if (re.test(txt)) {
            return JSON.stringify({ state: 'error', message: txt });
          }
        }
      }

      // 3. Check if an SMS / OTP verification code input is visible (without a password field, or as MFA modal).
      const inputs = Array.from(document.querySelectorAll('input')).filter(isVisible);
      const hasPassword = inputs.some(el => (el.type || '').toLowerCase() === 'password');
      const smsInput = inputs.find(el => {
        const hint = ((el.placeholder || '') + ' ' + (el.name || '') + ' ' + (el.id || '') + ' ' + (el.getAttribute('aria-label') || '')).toLowerCase();
        return /(短信验证码|6位验证码|动态码|手机验证码|验证码|verifycode|smscode|otp)/i.test(hint);
      });
      if (smsInput && !hasPassword) {
        return JSON.stringify({ state: 'sms_code' });
      }
      if (smsInput && smsInput.closest('[class*="modal"], [class*="dialog"], [class*="mfa"], [role="dialog"]')) {
        return JSON.stringify({ state: 'sms_code' });
      }

      return JSON.stringify({ state: 'pending' });
    })();
    """

    /// Generates a React/Vue-safe script to fill a detected SMS verification code into the visible OTP input.
    public static func makeFillSMSCodeScript(code: String) -> String {
        let codeLit = jsonLiteral(code)
        return """
        (function() {
          const CODE = \(codeLit);
          function isVisible(el) {
            if (!el) return false;
            const style = window.getComputedStyle(el);
            if (!style || style.display === 'none' || style.visibility === 'hidden') return false;
            const r = el.getBoundingClientRect();
            return r.width > 4 && r.height > 4;
          }
          const inputs = Array.from(document.querySelectorAll('input')).filter(isVisible);
          const target = inputs.find(el => {
            const hint = ((el.placeholder || '') + ' ' + (el.name || '') + ' ' + (el.id || '') + ' ' + (el.getAttribute('aria-label') || '')).toLowerCase();
            return /(验证码|动态码|verify|sms|otp|code)/i.test(hint);
          });
          if (!target) return false;
          const proto = window.HTMLInputElement && window.HTMLInputElement.prototype;
          const setter = proto && Object.getOwnPropertyDescriptor(proto, 'value') && Object.getOwnPropertyDescriptor(proto, 'value').set;
          target.focus();
          if (setter) setter.call(target, CODE); else target.value = CODE;
          target.dispatchEvent(new Event('input', { bubbles: true }));
          target.dispatchEvent(new Event('change', { bubbles: true }));
          return true;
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

    /// Extracts a 4–8 digit SMS verification code when an inbound message matches the given airline.
    public static func extractVerificationCode(
        fromSMS text: String,
        sender: String,
        issuerName: String
    ) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let combined = "\(sender) \(trimmed)".lowercased()

        let hasOTPWord = combined.contains("验证码")
            || combined.contains("动态码")
            || combined.contains("校验码")
            || combined.contains("verification code")
            || combined.contains("one-time")
            || combined.contains("otp")
        guard hasOTPWord else { return nil }

        let keywords = airlineSMSKeywords(for: issuerName)
        guard keywords.contains(where: { combined.contains($0) }) else { return nil }

        let patterns = [
            #"(?:验证码|动态码|校验码|verification code|code)[：:\s为是]*([0-9]{4,8})\b"#,
            #"\b([0-9]{4,8})\b(?=.{0,18}(?:验证码|动态码|校验码|分钟|有效|minutes))"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
                if let match = regex.firstMatch(in: trimmed, range: range),
                   match.numberOfRanges >= 2,
                   let codeRange = Range(match.range(at: 1), in: trimmed) {
                    return String(trimmed[codeRange])
                }
            }
        }
        return nil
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
            return ["国泰", "國泰", "亚洲万里通", "亞洲萬里通", "cathay"]
        case "ana":
            return ["全日空", "ana"]
        default:
            return [canonical.lowercased()]
        }
    }
}
