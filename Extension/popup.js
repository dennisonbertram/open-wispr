const TEXT = {
  sending: ['Sending names to OpenWispr', 'They appear in the transcript when you stop recording.'],
  ready: ['Ready', 'Start recording in OpenWispr to use names from this call.'],
  idle: ['Connected to OpenWispr', 'Join a Google Meet call to use its names.'],
  reload: ['Reload the Meet tab', 'It was open before this extension was added.'],
  unreadable: ['Can’t read names from this call', 'Google Meet may have changed. Update OpenWispr.'],
  disconnected: ['OpenWispr isn’t connected', 'In OpenWispr Settings, click Set Up next to Google Meet.'],
};

chrome.runtime.sendMessage('status').then((status) => {
  const [title, detail] = TEXT[status] ?? TEXT.disconnected;
  document.getElementById('title').textContent = title;
  document.getElementById('detail').textContent = detail;
});
