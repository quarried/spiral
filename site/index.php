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
?><!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<title>Spiral</title>
<link rel="icon" href="spiral.svg">
<style nonce="<?= $nonce ?>">
:root { font: 16px/1.5 -apple-system, BlinkMacSystemFont, system-ui, sans-serif; color: #192727; background: #fafbf9; --muted: #586767; --tint: #236c64; --well: #eef3f0; }
@media (prefers-color-scheme: dark) {
  :root { color: #f3f7f6; background: #101717; --muted: #a5b4b1; --tint: #91d4c4; --well: #1c2929; }
}
* { box-sizing: border-box; }
body { margin: 0; min-height: 100vh; min-height: 100svh; display: grid; place-items: center; padding: 1.5rem; }
main { text-align: center; max-width: 100%; min-width: 0; }
img { width: 6.25rem; height: auto; }
h1 { margin: .65rem 0 0; font-size: 3rem; letter-spacing: -.04em; line-height: 1.15; }
p { color: var(--muted); margin: .4rem 0; font-size: 1.1rem; }
button { margin: 1.65rem auto .65rem; max-width: 100%; cursor: pointer; display: flex; align-items: center; gap: 1.2rem; border-radius: .95rem; padding: 1rem 1.2rem; color: inherit; background: var(--well); border: 1px solid transparent; }
button:hover, button:focus-visible { border-color: var(--tint); }
code { text-align: left; overflow-wrap: anywhere; min-width: 0; font: 500 .95rem/1.5 ui-monospace, monospace; user-select: all; }
svg { flex: none; color: var(--tint); }
small { display: block; color: var(--muted); font-size: .88rem; }
a { color: var(--tint); text-underline-offset: .18em; }
</style>
</head>
<body>
<main>
  <img src="spiral.svg" alt="" width="100" height="100">
  <h1>Spiral</h1>
  <p>Analyze disk space on macOS and Linux.</p>
  <button type="button" aria-label="Copy install command" aria-describedby="command">
    <code id="command">script=$(curl -fsSL <?= htmlspecialchars($url, ENT_QUOTES) ?>) &amp;&amp; sh -c "$script"</code>
    <svg aria-hidden="true" width="19" height="19" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round">
      <rect x="8" y="8" width="13" height="13" rx="3"/><path d="M15 5a3 3 0 0 0-3-2H6a3 3 0 0 0-3 3v6a3 3 0 0 0 2 3"/>
    </svg>
  </button>
  <small><span role="status">Paste in Terminal to build Spiral.</span> <a href="source.tar.gz">Source</a></small>
</main>
<script nonce="<?= $nonce ?>">
const command = document.querySelector('code');
const statusLine = document.querySelector('[role=status]');
document.querySelector('button').onclick = async () => {
  try {
    await navigator.clipboard.writeText(command.textContent);
    statusLine.textContent = 'Copied. Paste in Terminal.';
  } catch {
    const range = document.createRange();
    range.selectNodeContents(command);
    getSelection().removeAllRanges();
    getSelection().addRange(range);
    statusLine.textContent = 'Copy the selected command and paste it in Terminal.';
  }
};
</script>
</body>
</html>
