// ElecSarthi web builder (no libraries, no network except this local server).
// The password lives only in the password input and in memory; it is never put in a
// URL, localStorage, sessionStorage or a cookie.
(function () {
  'use strict';
  const TOKEN = document.querySelector('meta[name="builder-token"]').content;
  const $ = (id) => document.getElementById(id);
  const PRESETS = [['Saffron', '#FF9933'], ['Green', '#2E7D32'], ['Blue', '#1E88E5'], ['Red', '#D32F2F'], ['Purple', '#7B1FA2']];

  // the texts of the slip design (mother tongue) and their optional English versions
  const SLIP_TEXTS = ['slip_party', 'slip_election', 'slip_leader_name', 'slip_vote_time', 'slip_title', 'slip_footer'];
  const SLIP_IDS = SLIP_TEXTS.concat(SLIP_TEXTS.map((k) => k + '_en'));
  const LANG = { hi: ['Hindi', 'हिन्दी'], pa: ['Punjabi', 'ਪੰਜਾਬੀ'] };

  const st = {
    session: null,
    dbOk: false,          // a valid .db is uploaded
    photo1Ok: false,
    photo2Ok: false,
    dbInfo: null,
    codeTouched: false,
    slipTouched: {},      // slip text fields the person edited (never overwritten by the .db prefill)
    slipImgs: { slip_leader: null, slip_symbol: null },   // ImageBitmaps for the preview
    slipOk: { slip_leader: false, slip_symbol: false },
    slipTimer: null,
    slipSamples: {},      // the first voter's slip lines: {hi: [...], pa: [...], en: [...]}
    formOk: false,
    loginChange: false,   // existing customer, but another password or mobile number
    datasetChange: false, // existing customer, but the uploaded file is another dataset
    lossKey: '',          // what the "workers will lose ..." box was shown for (customer + reasons)
    keepDeclined: new Set(),   // customers whose "keep the password" box was unticked by hand
    building: false,
    systemOk: false,      // this PC has Flutter, Android SDK, Java, the keystore ...
    validateTimer: null,
    validateSeq: 0,
  };

  // ------------------------------------------------------------------ api
  async function api(path, opts) {
    opts = opts || {};
    const headers = Object.assign({ 'X-Builder-Token': TOKEN }, opts.headers || {});
    if (opts.json !== undefined) {
      headers['Content-Type'] = 'application/json';
      opts.body = JSON.stringify(opts.json);
    }
    const resp = await fetch(path, { method: opts.method || 'GET', headers, body: opts.body });
    let data = {};
    try { data = await resp.json(); } catch (e) { /* not json */ }
    return { status: resp.status, data };
  }

  function upload(path, file, onProgress) {
    return new Promise((resolve, reject) => {
      const x = new XMLHttpRequest();
      x.open('POST', path);
      x.setRequestHeader('X-Builder-Token', TOKEN);
      x.setRequestHeader('X-Session', st.session);
      x.setRequestHeader('Content-Type', 'application/octet-stream');
      x.upload.onprogress = (e) => { if (e.lengthComputable && onProgress) onProgress(e.loaded / e.total); };
      x.onload = () => {
        let data = {};
        try { data = JSON.parse(x.responseText); } catch (e) { /* ignore */ }
        resolve({ status: x.status, data });
      };
      x.onerror = () => reject(new Error('Upload failed. Is the builder still running?'));
      x.send(file);
    });
  }

  // ------------------------------------------------------------------ helpers
  function setMsg(id, text, kind) {
    const el = $(id);
    el.textContent = text || '';
    el.className = 'msg' + (text ? ' ' + (kind || 'bad') : '');
  }

  function suggestCode() {
    const src = $('display_name').value + ' ' + $('app_label').value;
    const words = (src.match(/[A-Za-z0-9]+/g) || []);
    return words.join('_').toUpperCase().slice(0, 40);
  }

  function currentFields() {
    const slip = {};
    SLIP_IDS.forEach((k) => { slip[k] = k.startsWith('slip_vote_time') ? $(k).value : $(k).value.trim(); });
    return Object.assign(slip, {
      code: $('code').value.trim(),
      display_name: $('display_name').value.trim(),
      app_label: $('app_label').value.trim(),
      mobile: $('mobile').value.trim(),
      password: $('password').value,
      keep_password: $('keep_password').checked && !$('keep_row').classList.contains('hidden'),
      theme_color: $('theme_hex').value.trim(),
      photo1_fit: fitValue(),
      language: langValue(),
      slip_default_style: styleValue(),
      confirm_login_change: st.loginChange && $('confirm_loss').checked,
      confirm_dataset_change: st.datasetChange && $('confirm_loss').checked,
      dataset_id: st.dbInfo ? st.dbInfo.dataset_id : '',
      validity: $('validity').value,
      valid_until: $('valid_until').value,
    });
  }

  function langValue() { return document.querySelector('input[name="language"]:checked').value; }

  // The language changed (chosen by hand or by the uploaded data): names, warning, preview.
  function onLanguage() {
    const lang = langValue(), found = st.dbInfo && st.dbInfo.language;
    $('mt_name').textContent = LANG[lang][0];
    $('mt_seg').textContent = LANG[lang][1];
    const text = found && found !== lang
      ? 'Warning: the names in this .db file are in ' + LANG[found][0] + ', but you chose English + ' + LANG[lang][0] + '. The app would show ' + LANG[lang][0] + ' menus with ' + LANG[found][0] + ' names. Choose English + ' + LANG[found][0] + ' unless you really want this.'
      : '';
    setMsg('m_language', text, 'warn'); setMsg('m_language2', text, 'warn');
    $('m_language').classList.add('big'); $('m_language2').classList.add('big');
    scheduleSlip();
  }

  function styleValue() {
    const r = document.querySelector('input[name="slip_style"]:checked');
    return r ? r.value : 'photo';
  }

  // ------------------------------------------------------------------ required fields
  const REQUIRED_MSG = 'This field is required';
  // text inputs the builder's validation really requires (code, name, mobile, password unless kept)
  const REQUIRED_INPUTS = ['display_name', 'code', 'mobile', 'password'];
  function isEmptyRequired(id) {
    if (!REQUIRED_INPUTS.includes(id)) return false;
    if (id === 'password' && currentFields().keep_password) return false;
    return !$(id).value.trim();
  }

  // Called by Generate: marks every missing required field, scrolls to the first one.
  // Returns true when nothing is missing and the form passed the server checks.
  function checkRequiredBeforeBuild() {
    const missing = [];   // [element to scroll to, message setter]
    REQUIRED_INPUTS.forEach((id) => { $(id).dataset.touched = '1'; });
    $('validity').dataset.touched = '1';
    REQUIRED_INPUTS.forEach((id) => {
      if (isEmptyRequired(id)) {
        setMsg('m_' + id, REQUIRED_MSG, 'bad');
        $(id).classList.add('invalid');
        missing.push($(id));
      }
    });
    if (!$('validity').value || ($('validity').value === 'custom' && !$('valid_until').value)) {
      setMsg('m_validity', REQUIRED_MSG, 'bad');
      $('validity').classList.add('invalid');
      missing.push($('validity'));
    }
    if (!st.dbOk) { setMsg('m_db', REQUIRED_MSG, 'bad'); $('db').classList.add('invalid'); missing.push($('db')); }
    if (!st.photo2Ok) { setMsg('m_photo2', REQUIRED_MSG, 'bad'); $('photo2').classList.add('invalid'); missing.push($('photo2')); }
    if (lossOpen()) { setMsg('m_confirm_loss', REQUIRED_MSG, 'bad'); missing.push($('confirm_loss')); }
    if (st.dbOk && !$('confirm').checked) { setMsg('m_confirm', REQUIRED_MSG, 'bad'); missing.push($('confirm')); }
    if (!missing.length && !st.formOk) {
      const bad = document.querySelector('#form input.invalid, #form select.invalid, #form .msg.bad:not(:empty)');
      if (bad) missing.push(bad);
    }
    if (!missing.length) return true;
    missing.sort((a, b) => (a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1));
    const first = missing[0];
    const target = first.closest('label, .photo') || first;
    target.scrollIntoView({ behavior: 'smooth', block: 'center' });
    if (first.focus && first.type !== 'file') first.focus({ preventScroll: true });
    scheduleValidate();
    return false;
  }

  // ------------------------------------------------------------------ validation
  function scheduleValidate() {
    clearTimeout(st.validateTimer);
    st.validateTimer = setTimeout(validate, 250);
    refreshButtons();
  }

  async function validate() {
    const seq = ++st.validateSeq;
    const f = currentFields();
    const r = await api('/api/validate', { method: 'POST', json: f });
    if (seq !== st.validateSeq) return;
    const e = r.data.errors || {}, w = r.data.warnings || {};
    // Show errors only for fields the user has typed in (an empty form is not "wrong" yet).
    const touched = (id) => $(id).dataset.touched === '1';
    SLIP_IDS.forEach((k) => {
      if (e[k] && k.endsWith('_en')) $('slip_english').open = true;
      setMsg('m_' + k, e[k] || '', 'bad');
      $(k).classList.toggle('invalid', !!e[k]);
    });
    {
      // validity: the end date the server worked out is shown at once; an error only after the choice
      const vErr = e.validity;
      if (r.data.valid_till) setMsg('m_validity', 'Valid till ' + r.data.valid_till + ' (23:59:59 IST)', 'ok');
      else setMsg('m_validity', $('validity').dataset.touched === '1' ? (!$('validity').value ? REQUIRED_MSG : (vErr || '')) : '', 'bad');
      $('validity').classList.toggle('invalid', $('validity').dataset.touched === '1' && !r.data.valid_till);
    }
    ['code', 'display_name', 'app_label', 'mobile', 'password', 'theme_color'].forEach((k) => {
      const inputId = k === 'theme_color' ? 'theme_hex' : k;
      let msg = e[k];
      if (isEmptyRequired(inputId)) msg = REQUIRED_MSG;
      setMsg('m_' + k, touched(inputId) ? (msg || w[k] || '') : '', msg ? 'bad' : 'warn');
      $(inputId).classList.toggle('invalid', !!msg && touched(inputId));
    });
    st.formOk = Object.keys(e).length === 0 && f.display_name !== '';
    showExisting(f, r.data);
    refreshButtons();
  }

  // The customer may be there already: keep its password, or warn what a new login costs.
  function showExisting(f, d) {
    const now = currentFields();
    if (['code', 'mobile', 'password', 'keep_password', 'dataset_id'].some((k) => now[k] !== f[k])) return;   // typed on: a new check follows
    const code = f.code.toUpperCase();
    $('exists_note').classList.toggle('hidden', !d.exists);
    $('keep_row').classList.toggle('hidden', !d.can_keep_password);
    if (!d.can_keep_password && $('keep_password').checked) {
      $('keep_password').checked = false;      // another mobile number: a new password is needed
      newPassword();
    } else if (d.can_keep_password && !$('keep_password').checked && !st.keepDeclined.has(code)) {
      $('keep_password').checked = true;
      onKeepChange();
      return;                                  // checked again with the box ticked
    }
    showLoss(d, f);
  }

  // The red box: the login and / or the dataset changes. A new reason needs a new tick.
  function showLoss(d, f) {
    st.loginChange = !!d.login_change;
    st.datasetChange = !!d.dataset_change;
    const on = st.loginChange || st.datasetChange;
    const key = on ? JSON.stringify([f.code.toUpperCase(), st.loginChange, st.datasetChange && f.dataset_id]) : '';
    if (st.lossKey !== key) { $('confirm_loss').checked = false; setMsg('m_confirm_loss', ''); }
    st.lossKey = key;
    $('loss_login').classList.toggle('hidden', !st.loginChange);
    $('loss_dataset').textContent = !st.datasetChange ? ''
      : 'The uploaded file is another dataset (' + f.dataset_id + ') than this customer has now ('
        + (d.current_dataset_id || 'unknown') + '). To keep them, upload a file of the same dataset, or use another customer code.';
    $('login_loss').classList.toggle('hidden', !on);
  }

  // a loss that is not confirmed yet
  function lossOpen() { return (st.loginChange || st.datasetChange) && !$('confirm_loss').checked; }

  function clearReq(id) { if ($(id).textContent === REQUIRED_MSG) setMsg(id, ''); }

  function refreshButtons() {
    const f = currentFields();
    const haveLogin = f.keep_password || f.password.length > 0;
    $('confirm').disabled = !st.dbOk || st.building;
    if (!st.dbOk) $('confirm').checked = false;
    const ready = st.systemOk && st.dbOk && st.photo2Ok && $('confirm').checked && st.formOk && haveLogin && !st.building
      && !lossOpen();
    // Generate stays clickable so it can point at what is missing; only a running build
    // or a failed system check switch it off.
    $('go').disabled = st.building || !st.systemOk;
    $('go_hint').textContent = st.building ? 'A build is running…'
      : !st.systemOk ? 'This PC is not ready: see the System check at the top.'
      : ready ? 'Ready.'
      : lossOpen() ? 'Workers would lose their marks and numbers: read the red warning in section 2.'
      : 'Fill in the red fields (*), then press Generate.';
    // required-field messages go away once the field is fine
    if (st.dbOk) { clearReq('m_db'); $('db').classList.remove('invalid'); }
    if (st.photo2Ok) { clearReq('m_photo2'); $('photo2').classList.remove('invalid'); }
    if ($('confirm').checked) clearReq('m_confirm');
    if ($('confirm_loss').checked) clearReq('m_confirm_loss');
    document.querySelectorAll('#form input, #form button').forEach((el) => {
      if (el.id === 'go' || el.id === 'confirm') return;
      el.disabled = st.building;
    });
    // keeping the existing password: the typed/generated one is not used, so grey it out
    const keeping = f.keep_password && !st.building;
    $('password').disabled = st.building || keeping;
    $('gen_pw').disabled = st.building || keeping;
    $('toggle_pw').disabled = st.building || keeping;
    $('password').placeholder = keeping ? '(keeping the existing password)' : '';
  }

  function onKeepChange() {
    if ($('keep_password').checked) { $('password').value = ''; scheduleValidate(); }
    else { newPassword(); }
  }

  // ------------------------------------------------------------------ colour
  function setColor(hex, fromPicker) {
    hex = hex.toUpperCase();
    if (!/^#[0-9A-F]{6}$/.test(hex)) return;
    $('theme_hex').value = hex;
    $('theme_color').value = hex.toLowerCase();
    document.querySelectorAll('#presets button').forEach((b) => b.classList.toggle('sel', b.dataset.hex === hex));
    $('theme_hex').dataset.touched = '1';
    updateLook();
    scheduleValidate();
  }

  // ------------------------------------------------------------------ uploads
  async function onDb() {
    const file = $('db').files[0];
    if (!file) return;
    st.dbOk = false; st.dbInfo = null;
    onLanguage();
    $('confirm').checked = false;
    const panel = $('check');
    panel.className = 'check_panel';
    panel.textContent = 'Checking the file…';
    $('db_progress').classList.remove('hidden');
    refreshButtons();
    try {
      const r = await upload('/api/upload/db', file, (p) => {
        $('db_bar').style.width = Math.round(p * 100) + '%';
        $('db_pct').textContent = Math.round(p * 100) + '%';
      });
      $('db_progress').classList.add('hidden');
      renderCheck(r.status, r.data);
    } catch (err) {
      $('db_progress').classList.add('hidden');
      renderCheck(0, { ok: false, error: String(err.message || err) });
    }
    scheduleValidate();      // another dataset than this customer has now?
  }

  function el(tag, text, cls) {
    const e = document.createElement(tag);
    if (text !== undefined) e.textContent = text;
    if (cls) e.className = cls;
    return e;
  }

  function renderCheck(status, d) {
    const panel = $('check');
    panel.textContent = '';
    if (status >= 400 || d.ok === false) {
      panel.className = 'check_panel bad';
      panel.append(el('span', 'Not valid', 'badge bad'), el('p', d.error || 'The upload failed.'));
      return;
    }
    if (!d.valid) {
      panel.className = 'check_panel bad';
      panel.append(el('span', 'Not valid', 'badge bad'), el('p', d.error || 'The database is not valid.'),
        el('p', 'Fix the file and upload it again.', 'hint'));
      return;
    }
    st.dbOk = true; st.dbInfo = d;
    panel.className = 'check_panel good';
    panel.append(el('span', 'Valid database', 'badge ok'));
    const dl = el('dl');
    [['Dataset name', d.dataset_name || '(none)'], ['Dataset id', d.dataset_id], ['Version', String(d.dataset_version)],
      d.ac_no ? ['Vidhan Sabha (AC)', (d.ac_no + ' ' + (d.ac_name || '')).trim()]
        : ['Ward', d.ward_no ? 'वार्ड ' + d.ward_no : '(not set)'],
      ['Voters', Number(d.voters).toLocaleString('en-IN')],
      ['Names are in', d.language ? 'English + ' + LANG[d.language][0] : '(cannot tell)'],
      ['Parts (भाग)', String(d.parts)], ['Booths', String(d.booths)],
      ['Families', Number(d.families).toLocaleString('en-IN')],
      ['File size', d.size_mb + ' MB']].forEach(([k, v]) => {
      dl.append(el('dt', k), el('dd', v));
    });
    panel.append(dl);
    if (d.rows && d.rows.length) {
      panel.append(el('div', 'First ' + d.rows.length + ' voters', 'hint'));
      const wrap = el('div', undefined, 'tablewrap');
      const t = el('table');
      const head = el('tr');
      d.columns.forEach((c) => head.append(el('th', c)));
      t.append(head);
      d.rows.forEach((r) => { const tr = el('tr'); r.forEach((v) => tr.append(el('td', v))); t.append(tr); });
      wrap.append(t); panel.append(wrap);
    }
    if (d.warnings && d.warnings.length) {
      const ul = el('ul', undefined, 'warns');
      d.warnings.forEach((w) => ul.append(el('li', w)));
      panel.append(ul);
    }
    // prefill the slip design from the data (only fields the person has not edited)
    const pre = { slip_party: d.slip_party, slip_election: d.slip_election, slip_footer: d.slip_footer };
    Object.keys(pre).forEach((k) => { if (!st.slipTouched[k]) $(k).value = pre[k] || ''; });
    st.slipSamples = d.slip_samples || {};
    if (d.language) document.querySelector('input[name="language"][value="' + d.language + '"]').checked = true;
    onLanguage();
    scheduleValidate();
  }

  // photo 1 (splash) and photo 2 (login photo): previews are made from the chosen file in the
  // browser; the file is also uploaded (and checked by the same code the build uses).
  function setPreview(img, url) {
    if (img.dataset.url) URL.revokeObjectURL(img.dataset.url);
    img.dataset.url = url || '';
    if (url) { img.src = url; img.hidden = false; } else { img.removeAttribute('src'); img.hidden = true; }
  }

  async function onPhoto(kind) {
    const input = $(kind), msg = 'm_' + kind;
    const file = input.files[0];
    setMsg(msg, '');
    const img = $(kind === 'photo1' ? 'p1_img' : 'p2_img');
    const limit = kind === 'photo1' ? 20 : 10;
    const reset = () => {
      setPreview(img, '');
      input.value = '';
      st[kind + 'Ok'] = false;
      updateLook(); refreshButtons();
    };
    if (!file) { reset(); return; }
    if (file.size > limit * 1024 * 1024) { reset(); setMsg(msg, 'The photo is larger than ' + limit + ' MB.'); return; }
    setPreview(img, URL.createObjectURL(file));
    st[kind + 'Ok'] = false;
    updateLook(); refreshButtons();
    setMsg(msg, 'Checking the image…', 'warn');
    try {
      const r = await upload('/api/upload/' + kind, file);
      if (!r.data.ok) { reset(); setMsg(msg, r.data.error || 'The image was refused.'); return; }
      let text = 'OK. It will be shrunk to ' + r.data.width + 'x' + r.data.height + ' px, about ' + r.data.final_kb + ' KB.';
      if (kind === 'photo1' && r.data.original_width >= r.data.original_height) {
        text += ' This is a landscape image: a portrait one (1080x1920) fills a phone better.';
      }
      setMsg(msg, text, 'ok');
      st[kind + 'Ok'] = true;
      updateLook(); refreshButtons();
    } catch (err) { reset(); setMsg(msg, String(err.message || err)); }
  }

  async function removePhoto1() {
    await api('/api/photo1/remove', { method: 'POST', json: {}, headers: { 'X-Session': st.session } });
    $('photo1').value = '';
    setPreview($('p1_img'), '');
    st.photo1Ok = false;
    setMsg('m_photo1', '');
    updateLook(); refreshButtons();
  }

  function fitValue() { return document.querySelector('input[name="photo1_fit"]:checked').value; }

  // Redraws both previews: splash fit + colour, and the little login-screen mock.
  function updateLook() {
    const hex = $('theme_hex').value.trim();
    const colour = /^#[0-9A-Fa-f]{6}$/.test(hex) ? hex : '#3949AB';
    const phone = $('phone');
    phone.style.background = colour;
    phone.classList.toggle('fit', fitValue() === 'fit');
    $('p1_empty').hidden = !$('p1_img').hidden;
    $('p1_remove').classList.toggle('hidden', $('p1_img').hidden);
    $('fit_hint').textContent = fitValue() === 'fit'
      ? 'Fit: the whole image is visible; empty space is filled with the theme colour.'
      : 'Fill: covers the whole screen, the edges may be cropped.';
    const mock = $('mock');
    mock.style.setProperty('--accent', colour);
    mock.style.setProperty('--mock1', colour + '55');
    mock.style.setProperty('--mock2', '#f7f7fb');
    const n = $('display_name').value.trim();
    $('mock_name').textContent = n || 'Name';
    $('p2_initial').textContent = n ? Array.from(n)[0].toUpperCase() : '?';
    $('p2_initial').hidden = !$('p2_img').hidden;
  }

  // ------------------------------------------------------------------ slip design
  function scheduleSlip() {
    clearTimeout(st.slipTimer);
    st.slipTimer = setTimeout(drawSlip, 120);
  }

  function slipData() {
    const f = currentFields();
    const english = document.querySelector('input[name="slip_lang"]:checked').value === 'en';
    const lang = english ? 'en' : f.language;
    // same rules as SlipDesign (slip_design.dart): an empty English text = the normal one
    const text = (k) => (english && f[k + '_en'].trim()) || f[k];
    const title = text('slip_title');
    return {
      lang,
      party: text('slip_party'), election: text('slip_election'), leaderName: text('slip_leader_name'),
      voteTime: text('slip_vote_time'), footer: text('slip_footer'),
      title: !title || title === 'Voter Slip' ? window.SlipPreview.texts[lang].title : title,
      fields: st.slipSamples[lang] || [],
      style: styleValue(),
      leader: st.slipImgs.slip_leader, symbol: st.slipImgs.slip_symbol,
    };
  }

  async function drawSlip() {
    await window.SlipPreview.ready();
    const canvas = $('slip_canvas');
    let data = slipData();
    let sampleNote = '';
    if (!data.fields.length) {
      // no .db yet (or no printable fields): show example lines so the layout can be judged
      data = Object.assign({}, data, { fields: [
        { label: 'Voter Serial No', value: '25' }, { label: 'Ward No', value: '1' },
        { label: 'Id Card', value: 'ABC1234567' }, { label: 'Name', value: 'SAMPLE VOTER' },
        { label: 'Relative Name', value: 'Husband: SAMPLE RELATIVE WITH A LONG NAME' },
        { label: 'Age', value: '42' }, { label: 'Gender', value: 'Female' },
        { label: 'Booth No', value: '7' }, { label: 'Booth Address', value: 'Government School' }] });
      sampleNote = 'Example voter. Upload the .db file to see the first real voter.';
    } else { sampleNote = 'Shows the first voter of the uploaded .db file.'; }
    window.SlipPreview.render(canvas, data, { dark: $('slip_dark').checked });
    $('slip_hint').textContent = sampleNote + ' Printed 48 mm wide on 58 mm paper.';
  }

  function updateZoom() {
    const z = document.querySelector('input[name="slip_zoom"]:checked').value;
    $('paper').classList.toggle('z2', z === '2');
  }

  async function onSlipImage(kind) {
    const input = $(kind), msg = 'm_' + kind;
    const short = kind === 'slip_leader' ? 'sl' : 'ss';
    const img = $(short + '_img');
    const file = input.files[0];
    setMsg(msg, '');
    const reset = () => {
      setPreview(img, ''); input.value = ''; st.slipOk[kind] = false; st.slipImgs[kind] = null;
      $(short + '_empty').hidden = false; $(short + '_remove').classList.add('hidden');
      scheduleSlip();
    };
    if (!file) { reset(); return; }
    if (file.size > 10 * 1024 * 1024) { reset(); setMsg(msg, 'The image is larger than 10 MB.'); return; }
    setMsg(msg, 'Checking the image…', 'warn');
    try {
      const r = await upload('/api/upload/' + kind, file);
      if (!r.data.ok) { reset(); setMsg(msg, r.data.error || 'The image was refused.'); return; }
      st.slipImgs[kind] = await createImageBitmap(file);
      setPreview(img, URL.createObjectURL(file));
      $(short + '_empty').hidden = true; $(short + '_remove').classList.remove('hidden');
      st.slipOk[kind] = true;
      setMsg(msg, 'OK, about ' + r.data.final_kb + ' KB.', 'ok');
      scheduleSlip();
    } catch (err) { reset(); setMsg(msg, String(err.message || err)); }
  }

  async function removeSlipImage(kind) {
    await api('/api/slip_image/remove', { method: 'POST', json: { kind }, headers: { 'X-Session': st.session } });
    $(kind).value = '';
    const short = kind === 'slip_leader' ? 'sl' : 'ss';
    setPreview($(short + '_img'), ''); st.slipImgs[kind] = null; st.slipOk[kind] = false;
    $(short + '_empty').hidden = false; $(short + '_remove').classList.add('hidden');
    setMsg('m_' + kind, '');
    scheduleSlip();
  }

  // ------------------------------------------------------------------ build
  async function startBuild(overwrite) {
    const f = currentFields();
    const body = Object.assign({}, f, {
      session: st.session,
      overwrite: !!overwrite,
    });
    st.building = true;
    $('failed').classList.add('hidden'); $('done').classList.add('hidden');
    refreshButtons();
    const r = await api('/api/build', { method: 'POST', json: body });
    if (r.status === 409 && r.data.exists) {
      st.building = false; refreshButtons();
      const dlg = $('overwrite');
      dlg.showModal();
      dlg.addEventListener('close', function once() {
        dlg.removeEventListener('close', once);
        if (dlg.returnValue === 'ok') startBuild(true);
      });
      return;
    }
    if (r.data.login_change || r.data.dataset_change) {      // the page had not noticed yet (for example a very quick click)
      st.building = false;
      showLoss(r.data, f);
      refreshButtons();
      checkRequiredBeforeBuild();
      return;
    }
    if (!r.data.ok) {
      st.building = false; refreshButtons();
      showFailure(r.data.error || 'The build could not start.', []);
      return;
    }
    $('building').classList.remove('hidden');
    $('building').scrollIntoView({ behavior: 'smooth' });
    poll();
  }

  // ------------------------------------------------------------------ system check
  function renderSystem(d) {
    const list = $('sys_list');
    list.textContent = '';
    (d.items || []).forEach((i) => {
      const li = el('li', undefined, (i.ok ? 'ok' : 'bad') + (i.required ? '' : ' opt'));
      li.append(el('span', i.ok ? '\u2713' : '\u2717', 'dot'), el('span', i.name, 'name'));
      const box = el('span');
      box.append(el('span', i.detail || '', 'what'));
      if (!i.ok && i.fix) box.append(el('span', (i.required ? '' : '(optional) ') + i.fix, 'fix'));
      li.append(box);
      list.append(li);
    });
    st.systemOk = !!d.ok;
    const badge = $('sys_badge');
    badge.textContent = d.ok ? 'All ready' : 'Not ready';
    badge.className = 'badge ' + (d.ok ? 'ok' : 'bad');
    $('syscheck').classList.toggle('allgood', !!d.ok);
    $('sys_help').classList.toggle('hidden', !!d.ok);
    refreshButtons();
  }

  async function checkSystem(refresh) {
    $('sys_badge').textContent = 'checking…';
    $('sys_badge').className = 'badge';
    $('sys_again').disabled = true;
    try {
      const r = await api('/api/system' + (refresh ? '?refresh=1' : ''));
      if (r.status === 200) renderSystem(r.data);
      else renderSystem({ ok: false, items: [{ id: 'x', name: 'System check', ok: false, required: true, detail: 'could not run', fix: 'Close the builder and start it again with start_builder.bat.' }] });
    } finally { $('sys_again').disabled = false; }
  }

  async function poll() {
    const r = await api('/api/status');
    const s = r.data;
    $('step_text').textContent = 'Step ' + s.step + ' of ' + s.steps_total + ':';
    $('step_label').textContent = s.label;
    $('step_detail').textContent = s.detail || '';
    if (s.state === 'running') { setTimeout(poll, 1000); return; }
    st.building = false;
    $('building').classList.add('hidden');
    if (s.state === 'done') { await showDone(); }
    else { showFailure(s.error || 'The build failed.', s.log || [], s.fix || ''); }
    // the uploaded files were consumed by the build: a new build needs a new upload
    st.dbOk = false; $('confirm').checked = false;
    scheduleValidate();     // the saved login may be a new one now
  }

  function showFailure(text, log, fix) {
    $('fail_text').textContent = text;
    $('fail_fix').textContent = fix || '';
    $('fail_fix').classList.toggle('hidden', !fix);
    $('fail_log').textContent = (log || []).join('\n');
    $('failed').classList.remove('hidden');
    $('failed').scrollIntoView({ behavior: 'smooth' });
  }

  async function showDone() {
    const r = await api('/api/result');
    const d = r.data;
    const info = $('done_info');
    info.textContent = '';
    [['Customer', d.display_name + '  (' + d.customer_code + ')'], ['App label', d.app_label],
      ['Dataset', (d.dataset_name || d.dataset_id) + '  [' + d.dataset_id + ', v' + d.dataset_version + ']'],
      ['Voters', Number(d.voters).toLocaleString('en-IN')],
      ['App language', d.language_name || 'English + Hindi'],
      ...(d.language_warning ? [['Warning', d.language_warning]] : []),
      ['Valid till', (d.valid_till || '?') + '  (23:59:59 IST)'], ['APK', d.apk_name + '  (' + d.apk_size_mb + ' MB)'],
      ...(d.apk32_name ? [['APK (32-bit, old phones)', d.apk32_name + '  (' + d.apk32_size_mb + ' MB)']] : []),
      ['Version', 'v' + d.build_number + '  (app 1.0.' + d.build_number + ', Android code ' + (d.version_code || '?') + ')']].forEach(([k, v]) => { info.append(el('dt', k), el('dd', v)); });
    $('r_mobile').textContent = d.mobile;
    $('r_password').textContent = d.password;
    // both photos as chosen in this page (previews), with Photo 1's fit
    const p1 = $('p1_img'), p2 = $('p2_img');
    if (d.photo1 && !p1.hidden) { $('d_p1').src = p1.src; $('d_p1').hidden = false; } else { $('d_p1').hidden = true; }
    $('d_p1_none').hidden = !$('d_p1').hidden;
    $('d_phone').classList.toggle('fit', d.photo1_fit === 'fit');
    $('d_phone').style.background = d.theme_color;
    $('d_p1_cap').textContent = d.photo1 ? 'Photo 1 splash (' + d.photo1_fit + ')' : 'Photo 1: none';
    $('d_p2').src = p2.src;
    try { $('d_slip').src = $('slip_canvas').toDataURL('image/png'); } catch (e) { /* no thumbnail */ }
    const stx = d.slip_texts || {};
    $('d_slip_cap').textContent = 'Slip' + (d.slip_leader_photo ? ', leader photo' : '') + (d.slip_symbol ? ', symbol' : '') + (stx.slip_party ? ': ' + stx.slip_party : '');
    $('done').classList.remove('hidden');
    $('done').scrollIntoView({ behavior: 'smooth' });
    $('download').dataset.name = d.apk_name;
    $('download32').dataset.name = d.apk32_name || '';
    $('download32_box').classList.toggle('hidden', !d.apk32_name);
  }

  async function download(abi) {
    const resp = await fetch('/api/download' + (abi === '32' ? '?abi=32' : ''), { headers: { 'X-Builder-Token': TOKEN } });
    if (!resp.ok) { showFailure('The APK could not be downloaded.', []); return; }
    const blob = await resp.blob();
    const a = document.createElement('a');
    a.href = URL.createObjectURL(blob);
    a.download = $(abi === '32' ? 'download32' : 'download').dataset.name || 'ElecSarthi.apk';
    document.body.append(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(a.href), 10000);
  }

  // ------------------------------------------------------------------ wiring
  async function newPassword() {
    const r = await api('/api/password', { method: 'POST', json: {} });
    $('password').value = r.data.password;
    $('password').dataset.touched = '1';
    $('keep_password').checked = false;
    scheduleValidate();
  }

  function init() {
    PRESETS.forEach(([name, hex]) => {
      const b = document.createElement('button');
      b.type = 'button'; b.title = name; b.dataset.hex = hex; b.style.background = hex;
      b.setAttribute('aria-label', name);
      b.addEventListener('click', () => setColor(hex));
      $('presets').append(b);
    });

    ['display_name', 'code', 'app_label', 'mobile', 'password'].forEach((id) => {
      $(id).addEventListener('input', () => { $(id).dataset.touched = '1'; scheduleValidate(); });
    });
    $('display_name').addEventListener('input', () => { updateLook(); if (!st.codeTouched) $('code').value = suggestCode(); });
    $('app_label').addEventListener('input', () => { if (!st.codeTouched && !/[A-Za-z0-9]/.test($('display_name').value)) $('code').value = suggestCode(); });
    $('code').addEventListener('input', () => { st.codeTouched = $('code').value !== ''; });
    $('keep_password').addEventListener('change', () => {
      const code = $('code').value.trim().toUpperCase();
      if ($('keep_password').checked) st.keepDeclined.delete(code); else st.keepDeclined.add(code);
      onKeepChange();
    });
    $('confirm_loss').addEventListener('change', refreshButtons);
    $('toggle_pw').addEventListener('click', () => {
      const p = $('password'); const show = p.type === 'password';
      p.type = show ? 'text' : 'password'; $('toggle_pw').textContent = show ? 'Hide' : 'Show';
    });
    $('gen_pw').addEventListener('click', newPassword);
    $('theme_color').addEventListener('input', () => setColor($('theme_color').value));
    $('theme_hex').addEventListener('input', () => {
      let v = $('theme_hex').value.trim(); if (v && v[0] !== '#') v = '#' + v;
      $('theme_hex').dataset.touched = '1';
      if (/^#[0-9A-Fa-f]{6}$/.test(v)) setColor(v); else scheduleValidate();
    });
    $('db').addEventListener('change', onDb);
    $('photo1').addEventListener('change', () => onPhoto('photo1'));
    $('photo2').addEventListener('change', () => onPhoto('photo2'));
    $('p1_remove').addEventListener('click', removePhoto1);
    document.querySelectorAll('input[name="photo1_fit"]').forEach((r) => r.addEventListener('change', updateLook));
    SLIP_IDS.forEach((id) => {
      $(id).addEventListener('input', () => { st.slipTouched[id] = true; scheduleSlip(); scheduleValidate(); });
    });
    $('slip_leader').addEventListener('change', () => onSlipImage('slip_leader'));
    $('slip_symbol').addEventListener('change', () => onSlipImage('slip_symbol'));
    $('sl_remove').addEventListener('click', () => removeSlipImage('slip_leader'));
    $('ss_remove').addEventListener('click', () => removeSlipImage('slip_symbol'));
    $('validity').addEventListener('change', () => {
      $('validity').dataset.touched = '1';
      $('valid_until').classList.toggle('hidden', $('validity').value !== 'custom');
      scheduleValidate();
    });
    $('valid_until').min = new Date(Date.now() + 5.5 * 3600e3).toISOString().slice(0, 10); // today in IST
    $('valid_until').addEventListener('input', () => { $('validity').dataset.touched = '1'; scheduleValidate(); });
    document.querySelectorAll('input[name="language"]').forEach((r) => r.addEventListener('change', () => { onLanguage(); scheduleValidate(); }));
    document.querySelectorAll('input[name="slip_lang"]').forEach((r) => r.addEventListener('change', scheduleSlip));
    $('slip_dark').addEventListener('change', scheduleSlip);
    document.querySelectorAll('input[name="slip_style"]').forEach((r) => r.addEventListener('change', () => { scheduleSlip(); scheduleValidate(); }));
    document.querySelectorAll('input[name="slip_zoom"]').forEach((r) => r.addEventListener('change', updateZoom));
    $('confirm').addEventListener('change', refreshButtons);
    $('form').addEventListener('submit', (e) => { e.preventDefault(); if (!$('go').disabled && checkRequiredBeforeBuild()) startBuild(false); });
    $('download').addEventListener('click', () => download('64'));
    $('download32').addEventListener('click', () => download('32'));
    document.querySelectorAll('[data-copy]').forEach((b) => b.addEventListener('click', async () => {
      const text = $(b.dataset.copy).textContent;
      try { await navigator.clipboard.writeText(text); b.textContent = 'Copied'; }
      catch (e) { const r = document.createRange(); r.selectNodeContents($(b.dataset.copy)); const s = getSelection(); s.removeAllRanges(); s.addRange(r); b.textContent = 'Selected'; }
      setTimeout(() => { b.textContent = 'Copy'; }, 1500);
    }));

    setColor('#3949AB');
    updateLook();
    scheduleSlip();
    $('theme_hex').dataset.touched = '0';
    api('/api/session', { method: 'POST', json: {} }).then((r) => { st.session = r.data.session; });
    newPassword();
    $('password').dataset.touched = '0';
    $('sys_again').addEventListener('click', () => checkSystem(true));
    checkSystem(false);
    refreshButtons();
  }

  init();
})();
