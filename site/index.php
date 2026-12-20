<?php
declare(strict_types=1);
ini_set('display_errors', '0');
header_remove('X-Powered-By');
header('Cache-Control: no-store');
header('Vary: Accept, User-Agent');
header('X-Content-Type-Options: nosniff');

if (!in_array($_SERVER['REQUEST_METHOD'], ['GET', 'HEAD'], true)) {
    header('Allow: GET, HEAD');
    http_response_code(405);
    exit;
}

$host = $_SERVER['HTTP_HOST'] ?? '';
$base = rtrim(dirname($_SERVER['SCRIPT_NAME']), '/') . '/';
if (!preg_match('~^[a-zA-Z0-9.-]+(:[0-9]+)?$~D', $host) || !preg_match('~^/[a-zA-Z0-9_./-]*$~D', $base)) {
    http_response_code(400);
    exit;
}
$local = preg_match('~^(localhost|127\.0\.0\.1):[0-9]+$~D', $host);
$url = ($local ? 'http://' : 'https://') . $host . $base;
$source = __DIR__ . '/source.tar.gz';
if (!is_readable($source) || !is_readable(__DIR__ . '/install.sh')) {
    http_response_code(503);
    header('Content-Type: text/plain; charset=utf-8');
    exit("The Spiral installer is temporarily unavailable.\n");
}
$accept = strtolower($_SERVER['HTTP_ACCEPT'] ?? '');
$agent = $_SERVER['HTTP_USER_AGENT'] ?? '';
if (str_contains($accept, 'text/x-shellscript') ||
    (!str_contains($accept, 'text/html') && preg_match('~^(curl|wget|fetch|httpie)[/ ]~i', $agent))) {
    $script = file_get_contents(__DIR__ . '/install.sh');
    $hash = is_file($source) ? hash_file('sha256', $source) : false;
    if (!$hash || !$script) {
        http_response_code(503);
        exit;
    }
    header('Content-Type: text/x-shellscript; charset=utf-8');
    echo strtr($script, ["origin=''" => "origin='$url'", "checksum=''" => "checksum='$hash'"]);
    exit;
}
header('Content-Type: text/html; charset=utf-8');
$nonce = base64_encode(random_bytes(16));
header("Content-Security-Policy: default-src 'none'; img-src 'self'; style-src 'nonce-$nonce'; script-src 'nonce-$nonce'; frame-ancestors 'none'; base-uri 'none'");
$curl = $local ? "curl -qfsS --noproxy '*'" : "curl -qfsSL --proto '=https'";
$command = $curl . ' ' . ($base === '/' ? rtrim($url, '/') : $url) . ' | sh';
?><!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<meta name="description" content="See what’s using space on your Mac with Spiral’s disk usage map.">
<link rel="icon" href="spiral.svg" type="image/svg+xml">
<title>Spiral</title>
<style nonce="<?= $nonce ?>">
:root {
  --page: #fbfbfd; --ink: #1d1d1f; --well: #f0f0f3; --well-hover: #e8e8ed; --edge: rgb(0 0 0 / .06);
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", system-ui, sans-serif;
  -webkit-font-smoothing: antialiased;
}
@media (prefers-color-scheme: dark) {
  :root { --page: #000; --ink: #f5f5f7; --well: #1c1c1e; --well-hover: #232326; --edge: rgb(255 255 255 / .08); }
}
* { box-sizing: border-box; }
body {
  margin: 0; min-height: 100vh; min-height: 100svh; display: grid; place-items: center;
  color: var(--ink); background: var(--page); padding: 1rem 2vw;
}
main { min-width: 0; max-width: 41rem; display: flex; flex-direction: column; align-items: center; }
.logo svg { display: block; width: clamp(6rem, 24vw, 7.5rem); }
h1 { margin: .5rem 0 2rem; font-size: clamp(2.75rem, 7vw, 4rem); font-weight: 700; letter-spacing: -.035em; line-height: 1.05; }
button {
  display: flex; align-items: center; gap: min(3vw, 1.1rem); max-width: 100%;
  padding: .95rem min(3vw, 1.25rem); border: 1px solid var(--edge); border-radius: 1rem;
  background: var(--well); color: inherit; font: inherit; cursor: pointer;
  transition: background .2s, transform .2s cubic-bezier(.2, .8, .2, 1);
  -webkit-tap-highlight-color: transparent;
}
button:hover { background: var(--well-hover); }
button:active { transform: scale(.985); }
button:focus-visible { outline: 3px solid color-mix(in srgb, #0071e3 60%, transparent); outline-offset: 3px; }
code { min-width: 0; font: 500 clamp(.6875rem, 3.3vw, 1rem)/1.4 ui-monospace, "SF Mono", Menlo, monospace; overflow-wrap: anywhere; text-align: start; user-select: all; -webkit-user-select: all; }
.icon { position: relative; flex: none; width: 1.25rem; height: 1.25rem; }
.icon svg { position: absolute; inset: 0; transition: opacity .2s, transform .25s cubic-bezier(.2, .8, .2, 1); }
.icon .done { opacity: 0; transform: scale(.6); color: #30d158; }
.copied .icon .copy { opacity: 0; transform: scale(.6); }
.copied .icon .done { opacity: 1; transform: none; }
.sr { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); white-space: nowrap; }
@media (prefers-reduced-motion: reduce) { button, .icon svg { transition: none; } }
</style>
</head>
<body>
<main>
  <div class="logo" aria-hidden="true">
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="-19.5 -19.5 295 295">
      <defs><filter id="shadow" x="-20%" y="-20%" width="140%" height="140%"><feDropShadow dx="0" dy="3.54" stdDeviation="4.425" flood-opacity=".3"/></filter></defs>
      <image href="spiral.svg" width="256" height="256" filter="url(#shadow)"/>
    </svg>
  </div>
  <h1>Spiral</h1>
  <button id="copy" type="button" aria-label="Copy install command" aria-describedby="command">
    <code id="command"><?= htmlspecialchars($command, ENT_QUOTES) ?></code>
    <span class="icon" aria-hidden="true">
      <svg class="copy" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"><rect x="6.5" y="6.5" width="10" height="10" rx="2.4"/><path d="M13.5 6.5V5.4a1.9 1.9 0 0 0-1.9-1.9H5.4a1.9 1.9 0 0 0-1.9 1.9v6.2a1.9 1.9 0 0 0 1.9 1.9h1.1"/></svg>
      <svg class="done" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m4.5 10.5 3.5 3.5 7.5-8"/></svg>
    </span>
  </button>
  <span class="sr" id="status" role="status"></span>
</main>
<script nonce="<?= $nonce ?>">
const button = document.getElementById('copy');
const command = document.getElementById('command');
const status = document.getElementById('status');
let timer;
function select() {
  const range = document.createRange();
  range.selectNodeContents(command);
  getSelection().removeAllRanges();
  getSelection().addRange(range);
}
button.addEventListener('click', async () => {
  clearTimeout(timer);
  button.classList.remove('copied');
  try {
    await navigator.clipboard.writeText(command.textContent);
  } catch {
    status.textContent = 'Select the command and press ⌘C to copy it.';
    try {
      select();
      if (!document.execCommand('copy')) return;
      getSelection().removeAllRanges();
    } catch { return; }
  }
  button.classList.add('copied');
  status.textContent = 'Copied.';
  timer = setTimeout(() => { button.classList.remove('copied'); status.textContent = ''; }, 2000);
});
</script>
</body>
</html>
