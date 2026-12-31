// Live slip preview for the builder page.
//
// Draws the slip with the SAME layout numbers as lib/widgets/slip_widget.dart, with the SAME bundled
// fonts (NotoSansDevanagari, served from /font/slip.ttf, and NotoSansGurmukhi for the letters it does
// not have, from /font/slip_pa.ttf), and then converts it to 1 bit with the SAME
// rules as lib/services/escpos.dart (sharp threshold; Floyd-Steinberg only inside the photo and symbol
// areas). The browser shapes Hindi with HarfBuzz like Flutter does, so what you see is what the
// printer prints, up to a pixel of text anti-aliasing at letter edges.
(function () {
  'use strict';
  const FONT = 'NotoSansDevanagari, NotoSansGurmukhi';
  const C = {
    pad: 10, boxPad: 10, boxStroke: 2, indent: 20, safety: 6,
    photoW: 110, photoH: 130, symbol: 110,
    party: 26, election: 20, small: 16, symbolLabel: 18, title: 24, field: 22, footer: 20,
    lineHeight: 1.4,
  };
  // The fixed texts by slip language (tools/languages.py SLIP_CAPTION / SLIP_TITLE and
  // lib/l10n/app_text.dart). The title is used when the title field is empty or "Voter Slip".
  const TEXTS = {
    hi: { caption: 'चुनाव चिन्ह', title: 'मतदाता पर्ची' },
    pa: { caption: 'ਚੋਣ ਨਿਸ਼ਾਨ', title: 'ਵੋਟਰ ਪਰਚੀ' },
    en: { caption: 'Election Symbol', title: 'Voter Slip' },
  };
  const DARK = { threshold: 160, bias: 28 };
  const NORMAL = { threshold: 128, bias: 0 };

  function fontStr(size) { return '700 ' + size + 'px ' + FONT; }

  // Wraps [text] (words) into lines that fit [width]; later lines get [indent] less room.
  function wrap(ctx, text, size, width, indent) {
    ctx.font = fontStr(size);
    const out = [];
    let rest = String(text).trim();
    let first = true;
    while (rest) {
      const w = first ? width : width - (indent || 0);
      if (ctx.measureText(rest).width <= w) { out.push(rest); break; }
      // greedy: the longest run of whole words that fits; a single overlong word is cut by characters
      let cut = -1;
      for (let i = 1; i <= rest.length; i++) {
        if (rest[i] === ' ' || i === rest.length) {
          if (ctx.measureText(rest.slice(0, i)).width <= w) cut = i; else break;
        }
      }
      if (cut <= 0) {
        cut = 1;
        const chars = Array.from(rest);
        let acc = '';
        for (const ch of chars) {
          if (ctx.measureText(acc + ch).width > w) break;
          acc += ch;
        }
        cut = Math.max(1, acc.length);
      }
      out.push(rest.slice(0, cut).trimEnd());
      rest = rest.slice(cut).trimStart();
      first = false;
    }
    return out;
  }

  function lineBox(ctx, size) {
    const m = ctx.measureText('नM');
    const asc = m.fontBoundingBoxAscent, desc = m.fontBoundingBoxDescent;
    const h = size * C.lineHeight;
    return { h, base: (h - (asc + desc)) / 2 + asc };
  }

  function drawLines(ctx, lines, size, x, y, align, indent) {
    ctx.font = fontStr(size);
    const lb = lineBox(ctx, size);
    lines.forEach((t, i) => {
      ctx.textAlign = align;
      const ox = align === 'center' ? x : x + (i > 0 ? (indent || 0) : 0);
      ctx.fillText(t, ox, y + i * lb.h + lb.base);
    });
    return lines.length * lb.h;
  }

  // fit an image into a box: 'cover' crops, 'contain' letterboxes (white)
  function drawFitted(ctx, img, x, y, w, h, mode) {
    const iw = img.width, ih = img.height;
    const s = mode === 'cover' ? Math.max(w / iw, h / ih) : Math.min(w / iw, h / ih);
    const dw = iw * s, dh = ih * s;
    ctx.save();
    ctx.beginPath(); ctx.rect(x, y, w, h); ctx.clip();
    ctx.drawImage(img, x + (w - dw) / 2, y + (h - dh) / 2, dw, dh);
    ctx.restore();
  }

  /**
   * data: {party, election, leaderName, voteTime, title, footer, lang: 'hi'|'pa'|'en', fields:[{label,value}],
   *        leader: ImageBitmap|HTMLImageElement|null, symbol: same|null}
   * opts: {width: 384|576, dark: bool}
   * Draws into [canvas] (resized) and returns {width, height, black}.
   */
  function render(canvas, data, opts) {
    opts = opts || {};
    const W = opts.width || 384;
    const inner = W - 2 * C.pad;
    const boxInner = inner - 2 * (C.boxPad + C.boxStroke) - C.safety;
    const scratch = document.createElement('canvas');
    scratch.width = W; scratch.height = 10;
    const m = scratch.getContext('2d');

    // ---- layout pass (heights), mirroring the Flutter Column
    const full = data.style !== 'details'; // 'details' = only the voter details box
    const party = full && data.party ? wrap(m, data.party, C.party, inner) : [];
    const election = full && data.election ? wrap(m, data.election, C.election, inner) : [];
    const colW = inner / 2;
    const hasLeader = full && !!(data.leader || data.leaderName);
    const symbolOrTime = full && !!(data.symbol || data.voteTime);
    const leaderName = data.leaderName ? wrap(m, data.leaderName, C.small, colW) : [];
    const voteLines = [];
    if (data.voteTime) String(data.voteTime).split('\n').forEach((l) => { if (l.trim()) voteLines.push(...wrap(m, l, C.small, colW)); });
    const lh = (size) => size * C.lineHeight;
    let leftH = 0, rightH = 0;
    if (hasLeader) leftH = (data.leader ? C.photoH : 0) + (leaderName.length ? 2 + leaderName.length * lh(C.small) : 0);
    if (symbolOrTime) rightH = (data.symbol ? C.symbol + lh(C.symbolLabel) : 0) + voteLines.length * lh(C.small);
    const brandH = Math.max(leftH, rightH);
    const title = full && data.title ? wrap(m, data.title, C.title, inner) : [];
    const fieldLines = [];
    (data.fields || []).forEach((f) => {
      wrap(m, f.label + ' : ' + f.value, C.field, boxInner, C.indent).forEach((t, i) => fieldLines.push({ t, i }));
    });
    const boxH = fieldLines.length ? 2 * (C.boxPad + C.boxStroke) + fieldLines.length * lh(C.field) : 0;
    const footer = full && data.footer ? wrap(m, data.footer, C.footer, inner) : [];

    let H = C.pad;
    H += party.length * lh(C.party) + election.length * lh(C.election);
    if (hasLeader || symbolOrTime) H += 8 + brandH;
    if (title.length) H += 12 + title.length * lh(C.title);
    H += boxH;
    if (footer.length) H += 8 + footer.length * lh(C.footer);
    H += C.pad;
    H = Math.ceil(H);

    canvas.width = W; canvas.height = H;
    const ctx = canvas.getContext('2d', { willReadFrequently: true });
    ctx.imageSmoothingEnabled = true; ctx.imageSmoothingQuality = 'high';
    ctx.fillStyle = '#fff'; ctx.fillRect(0, 0, W, H);
    ctx.fillStyle = '#000'; ctx.textBaseline = 'alphabetic';

    // ---- draw pass
    const regions = [];
    let y = C.pad;
    y += drawLines(ctx, party, C.party, W / 2, y, 'center');
    y += drawLines(ctx, election, C.election, W / 2, y, 'center');
    if (hasLeader || symbolOrTime) {
      y += 8;
      const lx = C.pad, rx = C.pad + colW;
      if (hasLeader) {
        let yy = y;
        if (data.leader) {
          const px = lx + (colW - C.photoW) / 2;
          drawFitted(ctx, data.leader, px, yy, C.photoW, C.photoH, 'cover');
          regions.push([px, yy, C.photoW, C.photoH]);
          yy += C.photoH;
        }
        if (leaderName.length) { yy += 2; drawLines(ctx, leaderName, C.small, lx + colW / 2, yy, 'center'); }
      }
      if (symbolOrTime) {
        let yy = y;
        if (data.symbol) {
          const sx = rx + (colW - C.symbol) / 2;
          ctx.fillStyle = '#fff'; ctx.fillRect(sx, yy, C.symbol, C.symbol); ctx.fillStyle = '#000';
          drawFitted(ctx, data.symbol, sx, yy, C.symbol, C.symbol, 'contain');
          regions.push([sx, yy, C.symbol, C.symbol]);
          yy += C.symbol;
          yy += drawLines(ctx, [(TEXTS[data.lang] || TEXTS.hi).caption], C.symbolLabel, rx + colW / 2, yy, 'center');
        }
        drawLines(ctx, voteLines, C.small, rx + colW / 2, yy, 'center');
      }
      y += brandH;
    }
    if (title.length) { y += 6; y += drawLines(ctx, title, C.title, W / 2, y, 'center'); y += 6; }
    if (boxH) {
      ctx.save();
      ctx.lineWidth = C.boxStroke; ctx.setLineDash([8, 5]); ctx.strokeStyle = '#000';
      ctx.strokeRect(C.pad + C.boxStroke / 2, y + C.boxStroke / 2, inner - C.boxStroke, boxH - C.boxStroke);
      ctx.restore();
      const bx = C.pad + C.boxPad + C.boxStroke;
      let by = y + C.boxPad + C.boxStroke;
      ctx.font = fontStr(C.field);
      const lb = lineBox(ctx, C.field);
      fieldLines.forEach((l, k) => {
        ctx.textAlign = 'left';
        ctx.fillText(l.t, bx + (l.i > 0 ? C.indent : 0), by + k * lb.h + lb.base);
      });
      y += boxH;
    }
    if (footer.length) { y += 8; drawLines(ctx, footer, C.footer, W / 2, y, 'center'); }

    // ---- 1-bit conversion (same rules as toMono in escpos.dart)
    const q = opts.dark ? DARK : NORMAL;
    const img = ctx.getImageData(0, 0, W, H);
    const px = img.data;
    const luma = new Uint8Array(W * H);
    for (let i = 0; i < W * H; i++) {
      const a = px[i * 4 + 3];
      const c = (v) => Math.floor((v * a + 255 * (255 - a)) / 255);
      luma[i] = Math.floor((c(px[i * 4]) * 299 + c(px[i * 4 + 1]) * 587 + c(px[i * 4 + 2]) * 114) / 1000);
    }
    const black = new Uint8Array(W * H);
    for (let i = 0; i < W * H; i++) black[i] = luma[i] < q.threshold ? 1 : 0;
    regions.forEach(([rx0, ry0, rw, rh]) => {
      const left = Math.max(0, Math.round(rx0)), top = Math.max(0, Math.round(ry0));
      const right = Math.min(W, Math.round(rx0 + rw)), bottom = Math.min(H, Math.round(ry0 + rh));
      const w = right - left, h = bottom - top;
      if (w <= 0 || h <= 0) return;
      let cur = new Float64Array(w + 2), next = new Float64Array(w + 2);
      for (let yy = 0; yy < h; yy++) {
        for (let xx = 0; xx < w; xx++) {
          const old = Math.min(255, Math.max(0, luma[(top + yy) * W + left + xx] - q.bias)) + cur[xx + 1];
          const isBlack = old < 128;
          black[(top + yy) * W + left + xx] = isBlack ? 1 : 0;
          const err = old - (isBlack ? 0 : 255);
          cur[xx + 2] += err * 7 / 16;
          next[xx] += err * 3 / 16;
          next[xx + 1] += err * 5 / 16;
          next[xx + 2] += err * 1 / 16;
        }
        const t = cur; cur = next; next = t; next.fill(0);
      }
    });
    let count = 0;
    for (let i = 0; i < W * H; i++) {
      const v = black[i] ? 0 : 255;
      px[i * 4] = v; px[i * 4 + 1] = v; px[i * 4 + 2] = v; px[i * 4 + 3] = 255;
      count += black[i];
    }
    ctx.putImageData(img, 0, 0);
    return { width: W, height: H, black: count };
  }

  async function ready() {
    try { await document.fonts.load(fontStr(22), 'नमस्ते Name ਪੰਜਾਬੀ'); } catch (e) { /* render anyway */ }
  }

  window.SlipPreview = { render, ready, constants: C, texts: TEXTS };
})();
