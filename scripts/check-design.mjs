// Run with Node 20+ and a local Chrome. No server, account, or package install required.
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const base = new URL("../docs/design/", import.meta.url);
const read = (file) => readFileSync(new URL(file, base), "utf8");
const png = (file) => "data:image/png;base64," + readFileSync(new URL(file, base), "base64");
function bundle() {
  return read("index.html")
    .replaceAll("'self' data: file:", "data:")
    .replaceAll("'self' 'unsafe-inline' file:", "'unsafe-inline'")
    .replace(/<link rel="stylesheet" href="([\w.-]+)"\s*\/>/g, (_, file) => `<style>${read(file)}</style>`)
    .replace(/<script src="([\w.-]+)"><\/script>/g, (_, file) => {
      let js = read(file);
      if (file === "model.js") {
        const names = {};
        const issuers = js.slice(js.indexOf("const issuers ="), js.indexOf("const groups ="));
        for (const [, k] of issuers.matchAll(/^\s*(\w+):/gm)) {
          if (k !== "alipayhk") names[k] = png(`../../Sources/DealRadarCore/Resources/IssuerLogos/${k}.png`);
        }
        js = js
          .replace(
            /const images =[^]*?const poster =/,
            () => `const images=${JSON.stringify(names)};\nconst poster =`,
          )
          .replace(
            /const (poster|qr) = "([^"\n]+)";/g,
            (_, k, path) => `const ${k}=${JSON.stringify(png(path))};`,
          );
      }
      return `<script>${js.replaceAll("</script>", "<\\/script>")}</script>`;
    });
}
const html = bundle();
const dir = mkdtempSync(join(tmpdir(), "rf-check-"));
try {
  const file = join(dir, "check.html");
  const monitor = `<script>const pageErrors=[];window.addEventListener('error',e=>pageErrors.push(e.message || 'Resource load failed'),true);</script>`;
  const suite = `<script>window.addEventListener('load',()=>{
    try {
      ${read("checks.js")}
      if(pageErrors.length) throw Error(pageErrors.join('; '));
      document.body.textContent='DESIGN OK: '+checks+' assertions';
    } catch(error) {
      document.body.textContent='DESIGN FAILURE: '+error.message+' '+error.stack;
    }
  });</script>`;
  writeFileSync(
    file,
    html.replace("</head>", () => monitor + "</head>").replace("</body>", () => suite + "</body>"),
  );
  const chrome = process.env.CHROME_BIN || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
  const dom = execFileSync(
    chrome,
    [
      "--headless",
      "--disable-extensions",
      "--disable-background-networking",
      "--no-first-run",
      `--user-data-dir=${join(dir, "profile")}`,
      "--window-size=1560,1000",
      "--dump-dom",
      pathToFileURL(file).href,
    ],
    { encoding: "utf8", timeout: 45000, maxBuffer: 8000000, stdio: ["ignore", "pipe", "pipe"] },
  );
  const result = dom.match(/<body[^>]*>(DESIGN [^<]+)/)?.[1];
  if (!result?.startsWith("DESIGN OK:")) throw new Error(result || "Preview did not complete");
  console.log(result);
  if (process.argv[2]) writeFileSync(process.argv[2], html, { flag: "wx" });
} finally {
  rmSync(dir, { recursive: true, force: true });
}
