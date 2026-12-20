// Run with runGoogleDrivePickerTests(source). Uses a fake Google SDK, no account.
async function runGoogleDrivePickerTests(source) {
  const results = [];
  for (const action of ['picked', 'cancel', 'invalid']) {
    let disposed = 0;
    let callback;
    let observedToken;
    const picker = { dispose() { disposed++; }, setVisible() {
      callback({action: action === 'cancel' ? 'cancel' : 'picked',
        docs: action === 'invalid' ? [] : [{id: 'selected-file'}]});
    }};
    class DocsView { setIncludeFolders() { return this; } setSelectFolderEnabled() { return this; } }
    class PickerBuilder {
      addView() { return this; } setOAuthToken(token) { observedToken = token; return this; }
      setDeveloperKey() { return this; } setAppId() { return this; }
      setOrigin() { return this; } setLocale() { return this; } setTitle() { return this; }
      setCallback(value) { callback = value; return this; } build() { return picker; }
    }
    const google = {picker:{DocsView,PickerBuilder,Action:{CANCEL:'cancel',PICKED:'picked'}}};
    const window = {gapi:{load(_, options) { options.callback(); }},location:{origin:'https://app.example.invalid'}};
    new Function('window','document','google',source)(window,{},google);
    let failed = false;
    let result;
    try { result = await window.trimatrixPickDriveFile('synthetic-token','public-api-key','123'); }
    catch (_) { failed = true; }
    if (action === 'invalid' ? !failed : failed || result !== (action === 'cancel' ? null : 'selected-file')) throw new Error('Picker action failed: '+action);
    if(disposed !== 1 || observedToken !== 'synthetic-token') throw new Error('Picker cleanup/token failed');
    results.push(action);
  }
  return results;
}
