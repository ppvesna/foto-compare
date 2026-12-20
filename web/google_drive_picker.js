// No OAuth credentials or file selections are persisted by this bridge.
(() => {
  let loading;
  const load = () => loading ||= new Promise((resolve, reject) => {
    const ready = () => window.gapi.load('picker', {callback: resolve,
      onerror: () => reject(new Error('Не удалось загрузить выбор файлов Google Drive.')),
      timeout: 20000, ontimeout: () => reject(new Error('Google Drive не ответил. Повторите выбор файла.'))});
    if (window.gapi) { ready(); return; }
    const script = document.createElement('script');
    script.src = 'https://apis.google.com/js/api.js';
    const timer = setTimeout(() => { script.remove(); loading = undefined;
      reject(new Error('Google Drive не загрузился. Повторите выбор файла.')); }, 20000);
    script.onload = () => { clearTimeout(timer); ready(); };
    script.onerror = () => { clearTimeout(timer); script.remove(); loading = undefined;
      reject(new Error('Не удалось открыть Google Drive. Проверьте соединение.')); };
    document.head.appendChild(script);
  }).catch(error => { loading = undefined; throw error; });
  window.trimatrixPickDriveFile = async (token, apiKey, appId) => {
    await load();
    return new Promise((resolve, reject) => {
      let picker;
      try {
        const view = new google.picker.DocsView().setIncludeFolders(false).setSelectFolderEnabled(false);
        picker = new google.picker.PickerBuilder().addView(view)
          .setOAuthToken(token).setDeveloperKey(apiKey).setAppId(appId)
          .setOrigin(window.location.origin).setLocale('ru').setTitle('Выберите файл из своего Google Drive')
          .setCallback(data => {
            if (data.action === google.picker.Action.CANCEL) {
              picker.dispose(); resolve(null);
            } else if (data.action === google.picker.Action.PICKED) {
              const id = data.docs?.[0]?.id;
              picker.dispose();
              if (typeof id !== 'string' || !id) { reject(new Error('Google Drive не вернул файл.')); return; }
              resolve(id);
            }
          }).build();
        picker.setVisible(true);
      } catch (_) {
        if (picker) picker.dispose();
        reject(new Error('Не удалось открыть выбор файлов Google Drive. Проверьте настройки подключения.'));
      }
    });
  };
})();
