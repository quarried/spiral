const button = document.getElementById('copy');
const command = document.getElementById('command');
const feedback = document.getElementById('status');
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
    feedback.textContent = 'Select the command and press ⌘C to copy it.';
    try {
      select();
      if (!document.execCommand('copy')) return;
      getSelection().removeAllRanges();
    } catch { return; }
  }
  button.classList.add('copied');
  feedback.textContent = 'Copied.';
  timer = setTimeout(() => { button.classList.remove('copied'); feedback.textContent = ''; }, 2000);
});
