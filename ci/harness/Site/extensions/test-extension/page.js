chrome.runtime.sendMessage('hello').then(function (answer) {
  var line = document.createElement('p');
  line.textContent = answer;
  document.body.prepend(line);
});
