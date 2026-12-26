chrome.runtime.onMessage.addListener(function (message, sender, answer) {
  chrome.storage.local.get({ count: 0 }).then(function (kept) {
    chrome.storage.local.set({ count: kept.count + 1 }).then(function () { answer('hello ' + (kept.count + 1)); });
  });
  return true;
});
