'use strict';

/* ==========================================================
   小米音乐 3.0 —— 前端逻辑
   后端接口（LocalServer，全在进程内）：
   /api/sources  /api/search(SSE)  /api/stream/:token  /api/cover/:token
   /api/pimg?url=  /api/lyric/:token  /api/download(POST)  /api/download/:id/progress
   /api/file/:id
   ========================================================== */

const $ = (s) => document.querySelector(s);
const audio = $('#audio');

const S = {
  tracks: new Map(),   // token -> 曲目
  queue: [],           // 当前播放队列
  current: null,       // 当前 token
  sources: [],
  mode: 'list',        // list | single | shuffle
  page: 'pageHome',
  sheetTrack: null,
  searchES: null,
  hotTokens: [],
  histWords: [],
};

const HOT_WORDS = ['热歌', '华语流行', '周杰伦', '林俊杰', '粤语经典', '经典老歌',
  '轻音乐', '纯音乐', '怀旧金曲', '民谣', '说唱', '邓紫棋',
  '薛之谦', '陈奕迅', '英文歌', '钢琴曲'];
const HOME_KW = ['热歌', '华语流行', '经典老歌', '粤语金曲', '轻音乐', '民谣'];
const DL_COLS = [
  { t: '热歌榜', kw: '热歌' },
  { t: '华语流行', kw: '华语流行' },
  { t: '经典老歌', kw: '经典老歌' },
  { t: '粤语金曲', kw: '粤语经典' },
];

/* ---------------- 基础工具 ---------------- */
const esc = (s) => String(s == null ? '' : s).replace(/[&<>"]/g,
  (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
const fmt = (s) => {
  if (!isFinite(s) || s < 0) return '0:00';
  s = Math.floor(s);
  return Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0');
};
const mb = (b) => (b / 1048576).toFixed(1) + 'MB';
const pick = (arr, n) => {
  const a = arr.slice();
  for (let i = a.length - 1; i > 0; i--) {
    const j = Math.floor(Math.random() * (i + 1));
    [a[i], a[j]] = [a[j], a[i]];
  }
  return a.slice(0, n);
};

let toastTimer = null;
function toast(msg) {
  const el = $('#toast');
  el.textContent = msg;
  el.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.classList.remove('show'), 2400);
}

/* ---------------- 页面切换 ---------------- */
function switchPage(id) {
  S.page = id;
  document.querySelectorAll('.page').forEach((p) => p.classList.toggle('on', p.id === id));
  document.querySelectorAll('.tb').forEach((b) => b.classList.toggle('on', b.dataset.page === id));
  if (id === 'pageSearch') setTimeout(() => $('#searchInput').focus(), 120);
  if (id === 'pageMe') renderHistory();
}

document.querySelectorAll('.tb').forEach((b) => {
  b.onclick = () => switchPage(b.dataset.page);
});

/* ---------------- 音源 ---------------- */
async function loadSources() {
  try {
    S.sources = await fetch('/api/sources').then((r) => r.json());
  } catch { S.sources = []; }
  const wrap = $('#chips');
  wrap.innerHTML = '';
  S.sources.forEach((src) => {
    const chip = document.createElement('button');
    chip.type = 'button';
    chip.className = 'chip' + (src.default ? ' on' : '');
    chip.dataset.id = src.id;
    chip.innerHTML = '<span class="dot"></span>' + esc(src.label);
    chip.onclick = () => {
      chip.classList.toggle('on');
      if (!document.querySelectorAll('.chip.on').length) chip.classList.add('on');
    };
    wrap.appendChild(chip);
  });
}
const activeSources = () => [...document.querySelectorAll('.chip.on')].map((c) => c.dataset.id);

/* ---------------- 封面 ---------------- */
function coverEl(token, cls) {
  const t = S.tracks.get(token);
  if (t && t.cover_url) {
    const img = document.createElement('img');
    img.className = cls;
    img.loading = 'lazy';
    img.alt = '';
    img.src = '/api/cover/' + token;
    img.onerror = () => {
      const d = document.createElement('div');
      d.className = cls + ' ph';
      d.textContent = '♪';
      img.replaceWith(d);
    };
    return img;
  }
  const d = document.createElement('div');
  d.className = cls + ' ph';
  d.textContent = '♪';
  return d;
}

/* ---------------- 歌曲行 ---------------- */
function songRow(token, list, index, opts) {
  const t = S.tracks.get(token);
  if (!t) return null;
  const o = opts || {};
  const li = document.createElement('li');
  li.className = 'song' + (o.rank && index < 3 ? ' top' : '') +
    (S.current === token ? ' playing' : '');
  li.dataset.token = token;

  if (o.rank) {
    const idx = document.createElement('span');
    idx.className = 's-idx';
    idx.textContent = index + 1;
    li.appendChild(idx);
  }
  li.appendChild(coverEl(token, 's-cover'));

  const main = document.createElement('div');
  main.className = 's-main';
  const sub = [];
  if (t.singers) sub.push(esc(t.singers));
  if (t.album) sub.push(esc(t.album));
  if (t.duration) sub.push(esc(t.duration));
  const badge = t.lossless
    ? '<span class="s-badge ll">SQ</span>'
    : (t.source ? '<span class="s-badge">' + esc(t.source) + '</span>' : '');
  main.innerHTML =
    '<div class="s-title">' + esc(t.song_name || '未知曲目') + '</div>' +
    '<div class="s-sub">' + (badge || '') + '<span>' + (sub.join(' · ') || '未知艺人') + '</span></div>';
  li.appendChild(main);

  const act = document.createElement('button');
  act.className = 's-act';
  act.setAttribute('aria-label', '更多');
  act.innerHTML = '<svg viewBox="0 0 24 24" width="18" height="18" fill="currentColor">' +
    '<circle cx="5" cy="12" r="1.7"/><circle cx="12" cy="12" r="1.7"/><circle cx="19" cy="12" r="1.7"/></svg>';
  act.onclick = (e) => { e.stopPropagation(); openSheet(token); };
  li.appendChild(act);

  li.onclick = () => playFrom(list, index);
  return li;
}

function renderList(ul, tokens, opts) {
  ul.innerHTML = '';
  tokens.forEach((tk, i) => {
    const row = songRow(tk, tokens, i, opts);
    if (row) ul.appendChild(row);
  });
}

/* ---------------- 播放 ---------------- */
function ensureMeta(token) {
  const t = S.tracks.get(token);
  if (!t) return;
  $('#ppTitle').textContent = t.song_name || '未知曲目';
  $('#ppSub').textContent = (t.singers || '未知艺人') + (t.album ? ' · ' + t.album : '');
  $('#ppSrcTag').textContent = (t.lossless ? 'SQ·无损' : (t.source || '标准')) + (t.file_size ? ' · ' + t.file_size : '');
  $('#ppSizeTag').textContent = t.duration || '—';

  // 播放页模糊背景 + 黑胶封面
  const bg = $('#ppBg');
  const disc = $('#discCover');
  if (t.cover_url) {
    bg.style.backgroundImage = 'url("/api/cover/' + token + '")';
    disc.src = '/api/cover/' + token;
    disc.style.display = '';
    disc.onerror = () => { disc.style.display = 'none'; };
  } else {
    bg.style.backgroundImage = 'linear-gradient(140deg,#2B2F36,#111318)';
    disc.removeAttribute('src');
    disc.style.display = 'none';
  }

  // 迷你条
  $('#mini').hidden = false;
  $('#miniTitle').textContent = t.song_name || '未知曲目';
  $('#miniArtist').textContent = t.singers || '未知艺人';
  const mc = $('#miniCover');
  if (t.cover_url) {
    mc.src = '/api/cover/' + token;
    mc.style.visibility = '';
    mc.onerror = () => { mc.style.visibility = 'hidden'; };
  } else {
    mc.removeAttribute('src');
    mc.style.visibility = 'hidden';
  }
}

function markPlaying() {
  document.querySelectorAll('.song.playing').forEach((r) => r.classList.remove('playing'));
  document.querySelectorAll('.song[data-token="' + S.current + '"]').forEach((r) => r.classList.add('playing'));
}

function playFrom(list, index) {
  const token = list[index];
  if (!token) return;
  S.queue = list.slice();
  play(token);
}

function play(token) {
  const t = S.tracks.get(token);
  if (!t) return;
  S.current = token;
  audio.src = '/api/stream/' + token;
  audio.play().catch(() => toast('这首歌暂时播不了，换一首试试'));
  ensureMeta(token);
  markPlaying();
  loadLyric(token);
  pushHistory(t);
}

function step(dir) {
  if (!S.queue.length) return;
  if (S.mode === 'shuffle') {
    const others = S.queue.filter((t) => t !== S.current);
    play(others.length ? others[Math.floor(Math.random() * others.length)] : S.current);
    return;
  }
  const i = S.queue.indexOf(S.current);
  const next = S.queue[i + dir];
  if (next) play(next);
  else if (S.mode === 'list') toast(dir > 0 ? '已经是最后一首' : '已经是第一首');
}

function togglePlay() {
  if (!S.current) {
    if (S.hotTokens.length) playFrom(S.hotTokens, 0);
    else toast('先找一首歌');
    return;
  }
  if (audio.paused) audio.play();
  else audio.pause();
}

function syncPlayIcon(playing) {
  document.querySelectorAll('.ic-play').forEach((e) => { e.style.display = playing ? 'none' : 'block'; });
  document.querySelectorAll('.ic-pause').forEach((e) => { e.style.display = playing ? 'block' : 'none'; });
  $('#disc').classList.toggle('spinning', playing);
}

/* 让安卓侧起前台服务 + WakeLock；浏览器里是空操作 */
function nativePlayback(active, title, artist) {
  try {
    if (window.Native && window.Native.playback) {
      window.Native.playback(!!active, title || '', artist || '');
    }
  } catch (e) { /* ignore */ }
}

audio.addEventListener('play', () => {
  syncPlayIcon(true);
  const t = S.tracks.get(S.current);
  nativePlayback(true, t ? t.song_name : '', t ? t.singers : '');
});
audio.addEventListener('pause', () => {
  syncPlayIcon(false);
  nativePlayback(false, '', '');
});
audio.addEventListener('ended', () => {
  if (S.mode === 'single') { audio.currentTime = 0; audio.play(); return; }
  step(1);
});
audio.addEventListener('loadedmetadata', () => {
  $('#durTime').textContent = fmt(audio.duration);
});
audio.addEventListener('timeupdate', () => {
  const d = audio.duration || 0;
  const c = audio.currentTime || 0;
  const p = d ? Math.min(100, (c / d) * 100) : 0;
  $('#curTime').textContent = fmt(c);
  $('#seekFill').style.width = p + '%';
  $('#seekKnob').style.left = p + '%';
  $('#miniFill').style.width = p + '%';
  syncLyric(c);
});
audio.addEventListener('error', () => {
  if (S.current) toast('音源解析失败，换一首');
});

$('#playBtn').onclick = togglePlay;
$('#miniPlay').onclick = togglePlay;
$('#prevBtn').onclick = () => step(-1);
$('#nextBtn').onclick = () => step(1);
$('#miniNext').onclick = () => step(1);

/* 拖动进度 */
function dragControl(track, onSet) {
  const handle = (e) => {
    const rect = track.getBoundingClientRect();
    const x = (e.touches ? e.touches[0].clientX : e.clientX) - rect.left;
    onSet(Math.min(1, Math.max(0, x / rect.width)));
  };
  let dragging = false;
  const down = (e) => { dragging = true; handle(e); e.preventDefault(); };
  track.addEventListener('mousedown', down);
  track.addEventListener('touchstart', down, { passive: false });
  window.addEventListener('mousemove', (e) => dragging && handle(e));
  window.addEventListener('touchmove', (e) => dragging && handle(e), { passive: false });
  window.addEventListener('mouseup', () => { dragging = false; });
  window.addEventListener('touchend', () => { dragging = false; });
}
dragControl($('#seekTrack'), (r) => {
  if (audio.duration) {
    audio.currentTime = r * audio.duration;
    $('#curTime').textContent = fmt(audio.currentTime);
  }
});

/* 播放模式 */
const MODES = [
  { id: 'list', label: '顺序播放' },
  { id: 'single', label: '单曲循环' },
  { id: 'shuffle', label: '随机播放' },
];
$('#modeBtn').onclick = () => {
  const i = MODES.findIndex((m) => m.id === S.mode);
  S.mode = MODES[(i + 1) % MODES.length].id;
  $('#modeBtn').classList.toggle('on', S.mode !== 'list');
  toast('已切换：' + MODES.find((m) => m.id === S.mode).label);
};

/* ---------------- 播放页开合 ---------------- */
function openPlayer() {
  if (!S.current) { togglePlay(); return; }
  ensureMeta(S.current);
  $('#playerPage').classList.add('open');
}
$('#ppClose').onclick = () => $('#playerPage').classList.remove('open');
$('#miniTitle').onclick = openPlayer;
$('#miniArtist').onclick = openPlayer;
$('#miniCover').onclick = openPlayer;
$('#ppMore').onclick = () => S.current && openSheet(S.current);
$('#ppDownload').onclick = () => S.current && startDownload(S.current);
$('#ppLike').onclick = () => toast('收藏功能还没接');
$('#ppListBtn').onclick = () => { $('#playerPage').classList.remove('open'); switchPage('pageDl'); };
$('#ppLyricToggle').onclick = () => {
  const l = $('#ppLyric');
  l.style.visibility = l.style.visibility === 'hidden' ? '' : 'hidden';
};
$('#listBtn').onclick = () => { $('#playerPage').classList.remove('open'); switchPage('pageDl'); };

/* ---------------- 歌词 ---------------- */
let lyricLines = [];
let lyricActive = -1;

async function loadLyric(token) {
  const box = $('#ppLyric');
  lyricLines = [];
  lyricActive = -1;
  box.innerHTML = '<div class="ly-empty">加载歌词…</div>';
  try {
    const { lyric } = await fetch('/api/lyric/' + token).then((r) => r.json());
    lyricLines = parseLRC(lyric);
  } catch { lyricLines = []; }

  if (!lyricLines.length) {
    box.innerHTML = '<div class="ly-empty">纯音乐 / 暂无歌词</div>';
    return;
  }
  const inner = document.createElement('div');
  inner.className = 'ly-inner';
  lyricLines.forEach((l, i) => {
    const d = document.createElement('div');
    d.className = 'ly-line';
    d.dataset.i = i;
    d.textContent = l.text;
    d.onclick = () => { if (audio.duration) audio.currentTime = l.t; };
    inner.appendChild(d);
  });
  box.innerHTML = '';
  box.appendChild(inner);
  centerLyric(0, true);
}

function parseLRC(text) {
  if (!text) return [];
  const out = [];
  for (const line of String(text).split('\n')) {
    const times = [...line.matchAll(/\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]/g)];
    const content = line.replace(/\[[^\]]*\]/g, '').trim();
    if (!content) continue;
    for (const m of times) {
      const t = (+m[1]) * 60 + (+m[2]) + (m[3] ? +('0.' + m[3]) : 0);
      out.push({ t, text: content });
    }
  }
  return out.sort((a, b) => a.t - b.t);
}

function centerLyric(idx, instant) {
  const box = $('#ppLyric');
  const inner = box.querySelector('.ly-inner');
  if (!inner) return;
  const el = inner.children[idx];
  if (!el) return;
  if (instant) inner.style.transition = 'none';
  const y = el.offsetTop - (box.clientHeight - el.offsetHeight) / 2;
  inner.style.transform = 'translateY(' + (-y) + 'px)';
  if (instant) requestAnimationFrame(() => { inner.style.transition = ''; });
}

function syncLyric(c) {
  if (!lyricLines.length) return;
  let idx = -1;
  for (let i = 0; i < lyricLines.length; i++) {
    if (lyricLines[i].t <= c + 0.25) idx = i; else break;
  }
  if (idx === lyricActive) return;
  lyricActive = idx;
  const box = $('#ppLyric');
  box.querySelectorAll('.ly-line.active').forEach((e) => e.classList.remove('active'));
  const el = box.querySelector('.ly-line[data-i="' + idx + '"]');
  if (el) {
    el.classList.add('active');
    centerLyric(idx);
  }
}

/* ---------------- 搜索（SSE 流式） ---------------- */
function doSearch(q) {
  q = (q || '').trim();
  if (!q) return;
  if (S.searchES) { try { S.searchES.close(); } catch {} S.searchES = null; }

  pushWord(q);
  $('#searchIdle').hidden = true;
  $('#searchEmpty').hidden = true;
  const ul = $('#results');
  ul.innerHTML = '';
  $('#searchInput').value = q;

  const srcs = activeSources();
  const tokens = [];
  let count = 0;
  setStatus(true, '搜索中…');

  const url = '/api/search?q=' + encodeURIComponent(q) + '&sources=' + srcs.join(',');
  const es = new EventSource(url);
  S.searchES = es;

  es.addEventListener('result', (ev) => {
    const t = JSON.parse(ev.data);
    S.tracks.set(t.token, t);
    tokens.push(t.token);
    count++;
    const row = songRow(t.token, tokens, count - 1, {});
    if (row) ul.appendChild(row);
    setStatus(true, '已找到 ' + count + ' 首…');
  });
  es.addEventListener('done', () => {
    es.close();
    S.searchES = null;
    setStatus(false, count ? '共 ' + count + ' 首' : '');
    if (!count) {
      $('#searchEmpty').hidden = false;
      $('#searchEmptyTxt').textContent = '「' + q + '」没有找到，换个关键词试试';
    }
  });
  es.onerror = () => {
    es.close();
    S.searchES = null;
    setStatus(false, count ? '共 ' + count + ' 首' : '');
    if (!count) toast('搜索断了，检查网络后重试');
  };
}

function setStatus(busy, text) {
  const el = $('#searchStatus');
  el.innerHTML = (busy ? '<span class="spin"></span>' : '') + esc(text || '');
}

$('#searchInput').addEventListener('input', () => {
  $('#clearInput').hidden = !$('#searchInput').value;
});
$('#searchInput').addEventListener('keydown', (e) => {
  if (e.key === 'Enter') { e.target.blur(); doSearch(e.target.value); }
});
$('#clearInput').onclick = () => {
  $('#searchInput').value = '';
  $('#clearInput').hidden = true;
  $('#results').innerHTML = '';
  $('#searchIdle').hidden = false;
  $('#searchEmpty').hidden = true;
  setStatus(false, '');
  $('#searchInput').focus();
};
$('#cancelSearch').onclick = () => switchPage('pageHome');

/* 热门搜索 / 搜索历史词 */
function renderHotWords() {
  const box = $('#hotWords');
  box.innerHTML = '';
  pick(HOT_WORDS, 10).forEach((w, i) => {
    const b = document.createElement('button');
    b.className = 'hw';
    b.innerHTML = (i < 3 ? '<b>' + (i + 1) + '</b>' : '') + esc(w);
    b.onclick = () => { switchPage('pageSearch'); doSearch(w); };
    box.appendChild(b);
  });
}
function renderHistWords() {
  const box = $('#histWords');
  box.innerHTML = '';
  if (!S.histWords.length) {
    box.innerHTML = '<span style="font-size:12px;color:#BFC5CB">还没有搜索记录</span>';
    return;
  }
  S.histWords.slice(0, 10).forEach((w) => {
    const b = document.createElement('button');
    b.className = 'hw';
    b.textContent = w;
    b.onclick = () => doSearch(w);
    box.appendChild(b);
  });
}
function pushWord(w) {
  S.histWords = [w, ...S.histWords.filter((x) => x !== w)].slice(0, 20);
  try { localStorage.setItem('xm_kw_v1', JSON.stringify(S.histWords)); } catch {}
  renderHistWords();
}
function readWords() {
  try { return JSON.parse(localStorage.getItem('xm_kw_v1') || '[]') || []; } catch { return []; }
}
$('#hotWordsRefresh').onclick = renderHotWords;
$('#clearHistWords').onclick = () => {
  S.histWords = [];
  try { localStorage.setItem('xm_kw_v1', '[]'); } catch {}
  renderHistWords();
};

/* ---------------- 首页 ---------------- */
function loadHome(forceKw) {
  const kw = forceKw || HOME_KW[Math.floor(Math.random() * HOME_KW.length)];
  $('#heroSub').textContent = '正在为你挑选 · ' + kw;
  const tokens = [];
  const ul = $('#hotList');
  ul.innerHTML = '<li class="song"><div class="s-main"><div class="s-sub">' +
    '<span class="spin"></span>加载中…</div></div></li>';

  const es = new EventSource('/api/search?q=' + encodeURIComponent(kw) +
    '&sources=' + activeSources().join(','));
  const finish = () => {
    try { es.close(); } catch {}
    if (!tokens.length) {
      ul.innerHTML = '<li class="song"><div class="s-main"><div class="s-sub">没取到歌，点「换一批」再试</div></div></li>';
      return;
    }
    S.hotTokens = tokens;
    renderList(ul, tokens, { rank: true });
    $('#heroSub').textContent = '今日为你挑了 ' + tokens.length + ' 首 · ' + kw;
  };
  es.addEventListener('result', (ev) => {
    const t = JSON.parse(ev.data);
    S.tracks.set(t.token, t);
    tokens.push(t.token);
    if (tokens.length >= 15) finish();
  });
  es.addEventListener('done', finish);
  es.onerror = finish;
}

function loadPlaylists() {
  const grid = $('#plist');
  grid.innerHTML = '';
  const cards = DL_COLS.map((c) => {
    const el = document.createElement('div');
    el.className = 'pl';
    el.innerHTML =
      '<div class="pl-cv"><div class="pl-count">歌单</div>' +
      '<button class="pl-play"><svg viewBox="0 0 24 24" width="14" height="14">' +
      '<path d="M9 6l10 6-10 6z" fill="currentColor"/></svg></button></div>' +
      '<div class="pl-t">' + esc(c.t) + '</div>' +
      '<div class="pl-s">为你精选</div>';
    el.onclick = () => { switchPage('pageSearch'); doSearch(c.kw); };
    grid.appendChild(el);
    return { el, kw: c.kw };
  });

  // 每张卡拿第一首结果的封面
  cards.forEach(({ el, kw }) => {
    const es = new EventSource('/api/search?q=' + encodeURIComponent(kw) +
      '&sources=' + activeSources().join(','));
    let done = false;
    const stop = () => { if (!done) { done = true; try { es.close(); } catch {} } };
    es.addEventListener('result', (ev) => {
      const t = JSON.parse(ev.data);
      S.tracks.set(t.token, t);
      if (!t.cover_url) return;
      stop();
      const cv = el.querySelector('.pl-cv');
      const img = document.createElement('img');
      img.src = '/api/cover/' + t.token;
      img.alt = '';
      img.onerror = () => {};
      cv.insertBefore(img, cv.firstChild);
    });
    es.addEventListener('done', stop);
    es.onerror = stop;
    setTimeout(stop, 12000);
  });
}

$('#heroPlay').onclick = () => {
  if (S.hotTokens.length) playFrom(S.hotTokens, 0);
  else toast('还没加载好，稍等一下');
};
$('#hotMore').onclick = () => loadHome();
$('#entryDl').onclick = () => switchPage('pageDl');
document.querySelectorAll('.entry[data-kw]').forEach((b) => {
  b.onclick = () => { switchPage('pageSearch'); doSearch(b.dataset.kw); };
});
$('#headSearch').onclick = () => switchPage('pageSearch');
$('#homeSearchPill').onclick = () => switchPage('pageSearch');
$('#pillHot').onclick = () => {
  const w = HOT_WORDS[Math.floor(Math.random() * HOT_WORDS.length)];
  switchPage('pageSearch');
  doSearch(w);
};

document.querySelectorAll('.tab').forEach((tab) => {
  tab.onclick = () => {
    document.querySelectorAll('.tab').forEach((t) => t.classList.remove('on'));
    tab.classList.add('on');
    const map = { '推荐': null, '乐馆': '华语流行', '榜单': '热歌榜', '最新': '新歌' };
    const kw = map[tab.dataset.tab];
    if (kw) loadHome(kw);
  };
});

/* ---------------- 动作面板 ---------------- */
function openSheet(token) {
  const t = S.tracks.get(token);
  if (!t) return;
  S.sheetTrack = token;
  $('#sheetTitle').textContent = t.song_name || '未知曲目';
  $('#sheetSub').textContent = (t.singers || '') + (t.duration ? ' · ' + t.duration : '');
  const sc = $('#sheetCover');
  if (t.cover_url) {
    sc.src = '/api/cover/' + token;
    sc.style.visibility = '';
    sc.onerror = () => { sc.style.visibility = 'hidden'; };
  } else {
    sc.removeAttribute('src');
    sc.style.visibility = 'hidden';
  }
  $('#sheetMask').classList.add('on');
  $('#sheet').classList.add('on');
}
function closeSheet() {
  $('#sheetMask').classList.remove('on');
  $('#sheet').classList.remove('on');
}
$('#sheetMask').onclick = closeSheet;
$('#sheetCancel').onclick = closeSheet;

document.querySelectorAll('.sheet-act').forEach((btn) => {
  btn.onclick = () => {
    const token = S.sheetTrack;
    if (!token) return;
    const act = btn.dataset.act;
    closeSheet();
    if (act === 'play') play(token);
    else if (act === 'next') {
      const i = S.queue.indexOf(S.current);
      S.queue.splice(i >= 0 ? i + 1 : S.queue.length, 0, token);
      toast('已插入下一首');
    } else if (act === 'dl') startDownload(token);
    else if (act === 'lyric') {
      if (S.current !== token) play(token);
      openPlayer();
    }
  };
});

/* ---------------- 下载 ---------------- */
let dlCount = 0;
async function startDownload(token) {
  const t = S.tracks.get(token);
  if (!t) return;
  switchPage('pageDl');
  try {
    const res = await fetch('/api/download', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ token }),
    }).then((r) => r.json());
    if (res.error) { toast(res.error); return; }
    const item = addDlItem(t);
    trackDownload(res.download_id, item);
  } catch {
    toast('下载启动失败');
  }
}

function addDlItem(t) {
  const list = $('#dlList');
  const empty = list.querySelector('.dl-empty');
  if (empty) empty.remove();
  const li = document.createElement('li');
  li.className = 'dl-item';
  li.innerHTML =
    '<div class="dl-name">' + esc(t.song_name) + ' · ' + esc(t.singers || '') + '</div>' +
    '<div class="dl-bar"><i></i></div>' +
    '<div class="dl-stat"><span class="prog">准备中…</span><span class="s"></span></div>';
  list.prepend(li);
  dlCount++;
  return li;
}

function trackDownload(id, item) {
  const es = new EventSource('/api/download/' + id + '/progress');
  es.addEventListener('progress', (ev) => {
    const d = JSON.parse(ev.data);
    const bar = item.querySelector('.dl-bar i');
    const prog = item.querySelector('.prog');
    const s = item.querySelector('.s');
    if (d.status === 'error') {
      item.classList.add('error');
      prog.textContent = '失败';
      s.textContent = (d.message || '').slice(0, 20);
      es.close();
      return;
    }
    const total = d.total || 0;
    const done = d.downloaded || 0;
    const pct = total ? Math.min(100, (done / total) * 100) : 6;
    bar.style.width = pct + '%';
    prog.textContent = mb(done) + (total ? ' / ' + mb(total) : '');
    if (d.status === 'downloading' && d.speed) s.textContent = mb(d.speed) + '/s';
    if (d.status === 'done') {
      item.classList.add('done');
      bar.style.width = '100%';
      prog.textContent = mb(d.total || done);
      s.textContent = '完成';
      const a = document.createElement('a');
      a.className = 'dl-save';
      a.href = '/api/file/' + id;
      a.textContent = '↓ 保存到本地';
      a.setAttribute('download', '');
      item.appendChild(a);
      es.close();
      toast('下载完成：' + (d.name || ''));
    }
  });
  es.onerror = () => es.close();
}

/* ---------------- 播放历史 ---------------- */
const HIST_KEY = 'xm_history_v1';
let history = readHistory();

function readHistory() {
  try { return JSON.parse(localStorage.getItem(HIST_KEY) || '[]') || []; } catch { return []; }
}
function writeHistory() {
  try { localStorage.setItem(HIST_KEY, JSON.stringify(history.slice(0, 100))); } catch {}
}
const histKey = (h) => (h.n || '') + '|' + (h.a || '');

function pushHistory(t) {
  const entry = {
    n: t.song_name || '未知曲目',
    a: t.singers || '未知艺人',
    al: t.album || '',
    c: t.cover_url || '',
    src: t.source || '',
    d: t.duration || '',
    ts: Date.now(),
  };
  history = history.filter((h) => histKey(h) !== histKey(entry));
  history.unshift(entry);
  writeHistory();
}

function renderHistory() {
  const list = $('#histList');
  if (!list) return;
  list.innerHTML = '';
  if (!history.length) {
    list.innerHTML = '<li class="song"><div class="s-main"><div class="s-sub">还没有播放记录</div></div></li>';
    return;
  }
  history.slice(0, 20).forEach((h) => {
    const li = document.createElement('li');
    li.className = 'song';
    li.innerHTML =
      '<div class="s-cover ph">♪</div>' +
      '<div class="s-main">' +
      '<div class="s-title">' + esc(h.n) + '</div>' +
      '<div class="s-sub"><span>' + esc(h.a) + (h.d ? ' · ' + esc(h.d) : '') + '</span></div>' +
      '</div>';
    const cv = li.querySelector('.s-cover');
    if (h.c) {
      const img = document.createElement('img');
      img.className = 's-cover';
      img.src = '/api/pimg?url=' + encodeURIComponent(h.c);
      img.onerror = () => {};
      cv.replaceWith(img);
    }
    li.onclick = () => replayHistory(h);
    list.appendChild(li);
  });
}

/* 历史里只有元信息，token 早失效：重新搜一遍再播 */
function replayHistory(h) {
  toast('正在解析：' + h.n);
  const tokens = [];
  let hit = false;
  const es = new EventSource('/api/search?q=' +
    encodeURIComponent(((h.n || '') + ' ' + (h.a || '')).trim()) +
    '&sources=' + activeSources().join(','));
  const stop = () => { try { es.close(); } catch {} };
  es.addEventListener('result', (ev) => {
    const t = JSON.parse(ev.data);
    S.tracks.set(t.token, t);
    tokens.push(t.token);
    if (!hit) {
      hit = true;
      stop();
      S.queue = tokens.slice();
      play(t.token);
    }
  });
  es.addEventListener('done', () => { if (!hit) { stop(); toast('没找到这首歌'); } });
  es.onerror = () => { if (!hit) { stop(); toast('解析失败'); } };
  setTimeout(() => { if (!hit) { stop(); toast('解析超时'); } }, 20000);
}

$('#histClear').onclick = () => {
  history = [];
  writeHistory();
  renderHistory();
  toast('历史已清空');
};

/* ---------------- 键盘快捷键（桌面调试用） ---------------- */
document.addEventListener('keydown', (e) => {
  if (e.target.tagName === 'INPUT') return;
  if (e.code === 'Space') { e.preventDefault(); togglePlay(); }
  if (e.code === 'Escape') $('#playerPage').classList.remove('open');
});

/* ---------------- 启动 ---------------- */
(async function boot() {
  S.histWords = readWords();
  renderHotWords();
  renderHistWords();
  await loadSources();
  loadHome();
  loadPlaylists();
  syncPlayIcon(false);
})();