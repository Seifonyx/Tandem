chrome.tabs.query({ active: true, currentWindow: true }).then(function (tabs) { document.getElementById('seen').textContent = 'popup sees ' + tabs[0].title; });
