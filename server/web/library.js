'use strict';

const $ = selector => document.querySelector(selector);
const details = $('#details');
const series = $('#series');
const player = $('#player');
const video = $('video');
const query = $('#query');
const filter = $('#filter');
const shelves = $('#shelves');
const searchbar = $('#searchbar');
let movies = [];
let picks = [];
let featured = 0;
let library = false;
let selected = null;
let playing = null;
let playWhenReady = null;
let timer, noticeTimer, lastSaved;
let request = 0;
let saving = Promise.resolve();

function element(tag, style, text) {
  const node = document.createElement(tag);
  if (style) node.className = style;
  if (text) node.textContent = text;
  return node;
}

function icon(name) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  const use = document.createElementNS(svg.namespaceURI, 'use');
  use.setAttribute('href', '#' + name);
  svg.setAttribute('aria-hidden', 'true');
  svg.append(use);
  return svg;
}

function button(label, action, symbol, style = 'glass') {
  const node = element('button', style, label);
  if (symbol) node.prepend(icon(symbol));
  node.onclick = action;
  return node;
}

function duration(seconds) {
  if (!(seconds > 0)) return '';
  const minutes = Math.max(1, Math.round(seconds / 60));
  return [minutes >= 60 && Math.floor(minutes / 60) + ' h', minutes % 60 && minutes % 60 + ' min']
    .filter(Boolean).join(' ');
}

function metadata(m, full = false) {
  const parts = [m.year, duration(m.duration)];
  if (full) parts.push(m.genres?.slice(0, 3).join(', '), m.rating && '★\u00a0' + m.rating.toFixed(1));
  return parts.filter(Boolean).join('  ·  ');
}

function status(m) {
  switch (m.status) {
    case 'ready': return m.position && m.duration > m.position ? duration(m.duration - m.position) + ' left' : metadata(m);
    case 'preparing': {
      const seconds = m.remainingSeconds;
      const eta = seconds ? ' · About ' + (seconds < 60 ? seconds + ' sec' : duration(seconds)) + ' left' : '';
      return 'Preparing · ' + Math.round(100 * m.progress) + '%' + eta;
    }
    case 'queued': return m.queuePosition ? 'Queue position · ' + m.queuePosition : 'Waiting to prepare';
    case 'failed': return 'Preparation failed';
    default: return 'Needs preparation';
  }
}

// Never put titles, filenames or server messages into HTML.
function artwork(m, wide, backdrop = false) {
  const frame = element('span', backdrop ? 'backdrop' : 'pic');
  const image = new Image();
  image.alt = '';
  if (!backdrop) image.loading = 'lazy';
  const art = wide ? m.backdropURL : m.posterURL;
  const title = element('span', 'fallback', m.title);
  image.onerror = () => {
    if (image.getAttribute('src') !== m.thumbURL) {
      image.src = m.thumbURL;
      if (!wide) frame.append(title);
    } else {
      image.remove();
      if (!backdrop) frame.append(title);
    }
  };
  image.src = art || m.thumbURL;
  frame.append(image);
  if (!wide && !art) frame.append(title);
  return frame;
}

// Keep the full file list for playback, watch filters and episode-specific searches.
function titles(term = '') {
  return movies.flatMap(m => {
    const e = m.episode;
    if (e?.count > 1 && e.series.toLocaleLowerCase().includes(term)) {
      if (!e.first) return [];
      return [{...m, seriesID:e.seriesID, title:e.series, added:e.latestAdded,
        position:0, watched:false, overview:null, summary:e.count + ' episodes'}];
    }
    return [m.title, m.file, ...(m.genres || [])].join(' ').toLocaleLowerCase().includes(term) ? [m] : [];
  });
}

function showSeries(id) {
  const list = movies.filter(m => m.episode?.seriesID === id);
  if (!list.length) { series.close(); return; }
  series.dataset.id = id;
  const container = $('#episodes');
  const focused = document.activeElement.dataset.episode;
  const offset = series.scrollTop;
  const title = element('h1', '', list[0].episode.series);
  title.id = 'series-title';
  container.replaceChildren(title);
  let season;
  for (const m of list) {
    const e = m.episode;
    if (season !== e.season) {
      season = e.season;
      container.append(element('h2', '', season ? 'Season ' + season : 'Specials'));
    }
    const row = button('', () => showDetails(m.id), null, 'episode');
    row.dataset.episode = m.id;
    const text = element('span');
    const info = [m.watched && !m.position && 'Watched', status(m)].filter(Boolean).join(' · ');
    text.append(element('span', '', e.label), element('span', 'sub', info));
    row.append(artwork(m, true), text, icon('next'));
    container.append(row);
    if (focused === m.id) row.focus({preventScroll:true});
  }
  const error = element('p');
  error.id = 'series-error';
  error.setAttribute('role','alert');
  container.append(error);
  if (!series.open) {
    series.showModal();
    series.scrollTop = 0;
  } else series.scrollTop = offset;
}

function openTitle(m) {
  if (m.seriesID) showSeries(m.seriesID);
  else showDetails(m.id);
}

function card(m, wide) {
  const node = button('', () => openTitle(m), null, 'card');
  node.dataset.movie = m.id;
  const pic = artwork(m, wide);
  if (m.position && m.duration) {
    const track = element('span', 'track');
    const fill = element('b');
    fill.style.width = Math.min(100, 100 * m.position / m.duration) + '%';
    track.append(fill);
    pic.append(track);
  } else if (m.watched) {
    const badge = element('span', 'badge');
    badge.append(icon('check'));
    pic.append(badge);
  }
  node.setAttribute('aria-label', [m.title, m.summary || status(m), m.watched && !m.position && 'Watched'].filter(Boolean).join(', '));
  node.append(pic, element('span', 'name', m.title), element('span', 'sub', m.summary || status(m)));
  return node;
}

const railObserver = new ResizeObserver(entries => {
  for (const {target} of entries) target.onscroll();
});

// A small sideways drift during a vertical trackpad swipe can snap the row
// to the next poster. Leave horizontal swipes and regular wheel input native.
function scrollPastRail(event) {
  if (!event.cancelable || event.ctrlKey || event.shiftKey || event.deltaMode !== WheelEvent.DOM_DELTA_PIXEL) return;
  if (!event.deltaX || Math.abs(event.deltaX) >= Math.abs(event.deltaY)) return;
  event.preventDefault();
  window.scrollBy({top: event.deltaY, behavior: 'instant'});
}

function section(title, list, rail = false, wide = false) {
  if (!list.length) return;
  const group = element('section');
  const row = element('div', rail ? (wide ? 'rail wide' : 'rail') : 'grid');
  if (!rail) row.style.setProperty('--count', list.length);
  if (title) {
    const heading = element('div', 'row-title');
    heading.append(element('h2', '', title));
    if (rail) {
      row.addEventListener('wheel', scrollPastRail, {passive: false});
      const arrows = element('div', 'arrows');
      for (const direction of [-1, 1]) {
        const move = button('', () => row.scrollBy({
          left: direction * row.clientWidth * 0.8,
          behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'instant' : 'smooth'
        }), direction < 0 ? 'prev' : 'next', 'circle glass');
        move.setAttribute('aria-label', (direction < 0 ? 'Previous in ' : 'Next in ') + title);
        arrows.append(move);
      }
      row.onscroll = () => {
        const end = row.scrollWidth - row.clientWidth;
        arrows.hidden = end <= 1;
        arrows.firstChild.disabled = row.scrollLeft <= 1;
        arrows.lastChild.disabled = row.scrollLeft >= end - 1;
      };
      railObserver.observe(row);
      heading.append(arrows);
    }
    group.append(heading);
  }
  row.append(...list.map(m => card(m, wide)));
  group.append(row);
  shelves.append(group);
}

function playButton(m) {
  return button(m.position ? 'Resume' : 'Play', () => play(m), 'play', 'primary');
}

function spotlight() {
  const m = picks[featured];
  const copy = element('div', 'copy');
  const actions = element('div', 'actions');
  if (m.seriesID) actions.append(button('View Episodes', () => openTitle(m), 'next', 'primary'));
  else {
    if (m.status === 'ready') actions.append(playButton(m));
    actions.append(button('More Info', () => openTitle(m), 'info'));
  }
  copy.append(element('div', 'eyebrow', 'FEATURED'), element('h1', '', m.title));
  const info = m.summary || metadata(m, true);
  if (info) copy.append(element('div', 'meta', info));
  if (m.overview) copy.append(element('p', 'overview', m.overview));
  copy.append(actions);
  $('#spotlight').replaceChildren(artwork(m, true, true), copy);
  $('#pager').hidden = picks.length < 2;
  $('#dots').replaceChildren(...picks.map((_, i) => element('i', featured === i ? 'current' : '')));
}

function render(keepPosition = false) {
  const searching = !searchbar.hidden;
  const home = !library && !searching;
  const empty = !movies.length;
  const offsets = keepPosition ? Array.from(shelves.querySelectorAll('.rail'), node => node.scrollLeft) : [];
  const focus = document.activeElement;
  const focusedRow = focus.closest('section')?.querySelector('h2')?.textContent;
  $('nav').hidden = empty;
  $('#find').hidden = empty;
  $('#library').setAttribute('aria-pressed', library && !searching);
  $('#home').setAttribute('aria-pressed', home);
  $('#feature').hidden = empty || !home;
  $('#welcome').hidden = !empty;
  $('#browse').hidden = empty;
  $('#heading').hidden = home;
  $('#heading h1').textContent = searching ? 'Search Results' : 'Library';
  filter.hidden = searching;
  $('#credit').hidden = !movies.some(m => m.tmdbID);
  railObserver.disconnect();
  shelves.replaceChildren();
  if (empty) {
    searchbar.hidden = true;
    $('#find').setAttribute('aria-expanded', false);
    $('#welcome h1').textContent = 'Your library is empty';
    $('#welcome p').textContent = 'Add videos to the shared folder on your computer. They’ll appear here automatically.';
    return;
  }
  if (home) {
    const all = titles();
    const recent = [...all].sort((a,b) => b.added - a.added);
    const priority = m => (m.status === 'ready' ? 2 : 0) + Number(!!m.backdropURL);
    const previous = picks[featured];
    const count = picks.length;
    picks = [...recent].sort((a,b) => priority(b) - priority(a)).slice(0, 5);
    featured %= picks.length;
    if (!keepPosition || count !== picks.length || JSON.stringify(previous) !== JSON.stringify(picks[featured])) {
      spotlight();
    }
    const continuing = movies.filter(m => m.position).sort((a,b) => b.watchedAt - a.watchedAt);
    section('Continue Watching', continuing, true, true);
    if (all.length > 8) section('Recently Added', recent.slice(0,12), true);
    section(all.length < movies.length ? 'Movies & Shows' : 'All Movies', all);
  } else {
    const term = query.value.trim().toLocaleLowerCase();
    const list = searching || filter.value === 'all' ? titles(term) : movies.filter(m => {
      if (filter.value === 'progress') return m.position;
      if (filter.value === 'watched') return m.watched && !m.position;
      if (filter.value === 'new') return !m.watched && !m.position;
      return true;
    });
    section('', list);
    if (!list.length) shelves.append(element('p', 'empty', searching ? 'No matching titles' : 'No titles in this category'));
  }
  shelves.querySelectorAll('.rail').forEach((row, i) => { row.scrollLeft = offsets[i] || 0; });
  if (keepPosition && focus.dataset.movie) {
    const cards = Array.from(shelves.querySelectorAll('.card')).filter(c => c.dataset.movie === focus.dataset.movie);
    const sameRow = cards.find(c => c.closest('section').querySelector('h2')?.textContent === focusedRow);
    (sameRow || cards[0])?.focus({preventScroll:true});
  }
}

function navigate(toLibrary, searching = false) {
  searchbar.hidden = !searching;
  $('#find').setAttribute('aria-expanded', searching);
  library = toLibrary;
  filter.value = 'all';
  query.value = '';
  render();
  window.scrollTo(0, 0);
  if (searching) query.focus();
}

$('#find').onclick = () => navigate(library, searchbar.hidden);
$('#cancel').onclick = () => navigate(library);
$('#home').onclick = () => navigate(false);
$('#library').onclick = () => navigate(true);
$('#forward').onclick = () => { featured = (featured + 1) % picks.length; spotlight(); };
$('#previous').onclick = () => { featured = (featured + picks.length - 1) % picks.length; spotlight(); };
query.oninput = () => render();
filter.onchange = () => render();
window.addEventListener('scroll', () => $('header').classList.toggle('solid', scrollY > 24), {passive:true});
document.addEventListener('keydown', e => {
  if (player.open || details.open || series.open) return;
  if (e.key === 'Escape' && !searchbar.hidden) navigate(library);
  if (e.key === '/' && movies.length && e.target !== query) {
    e.preventDefault();
    navigate(library, true);
  }
});

function report(message) {
  if ((details.open || series.open) && !player.open) {
    $(details.open ? '#detail-error' : '#series-error').textContent = message;
    return;
  }
  $('#notice').textContent = message;
  $('#notice').hidden = false;
  clearTimeout(noticeTimer);
  noticeTimer = setTimeout(() => { $('#notice').hidden = true; }, 5000);
}

async function api(path, options) {
  const response = await fetch('/api/movies' + path, options);
  if (!response.ok) throw new Error('Request failed');
  return response.json();
}

async function load() {
  const version = ++request;
  clearTimeout(timer);
  try {
    const list = await api('');
    if (version !== request || playing) return;
    $('header').classList.remove('offline');
    const priorSelection = movies.find(m => m.id === selected);
    const changed = JSON.stringify(list) !== JSON.stringify(movies);
    movies = list;
    if (changed || !movies.length || !$('#reload').hidden) {
      $('#reload').hidden = true;
      render(true);
      if (series.open) showSeries(series.dataset.id);
      if (details.open && JSON.stringify(priorSelection) !== JSON.stringify(movies.find(m => m.id === selected))) {
        showDetails(selected);
      }
    }
  } catch {
    $('header').classList.add('offline');
    if (!movies.length) {
      $('#welcome h1').textContent = 'Server unavailable';
      $('#welcome p').textContent = 'Check that MovieStream is running and sharing on your network.';
      $('#reload').hidden = false;
    } else report('Connection lost. Trying again shortly.');
  } finally {
    if (version === request && !playing) {
      const converting = movies.some(m => ['preparing','queued'].includes(m.status));
      timer = setTimeout(load, converting ? 2000 : 30000);
    }
  }
}

async function update(m, path, method, data) {
  try {
    await api('/' + m.id + '/' + path, {method, headers:{'Content-Type':'application/json'}, body:JSON.stringify(data)});
    if (!playing) await load();
  } catch {
    report('Couldn’t update this movie. Please try again.');
  }
}

async function prepare(m, autoplay) {
  const intent = {id:m.id};
  if (autoplay) {
    playWhenReady = intent;
    showDetails(m.id);
  }
  try {
    await api('/' + m.id + '/prepare', {method:'POST'});
    await load();
  } catch {
    if (playWhenReady === intent) playWhenReady = null;
    if (details.open && selected === m.id) {
      showDetails(m.id);
      report('Couldn’t start preparation. Check your connection and try again.');
    }
  }
}

function showDetails(id) {
  const m = movies.find(item => item.id === id);
  if (!m) { details.close(); return; }
  selected = id;
  if (playWhenReady?.id !== id || m.status === 'failed') playWhenReady = null;
  const startNow = playWhenReady && m.status === 'ready';
  const article = $('article');
  const focusIndex = Array.from(article.querySelectorAll('.actions > *')).indexOf(document.activeElement);
  const title = element('h1', '', m.title);
  title.id = 'movie-title';
  const actions = element('div', 'actions');
  article.replaceChildren(artwork(m, true, true), title, element('div', 'meta', metadata(m, true)));
  if ((m.position && m.duration > m.position) || m.status !== 'ready') article.append(element('p', '', status(m)));
  if (m.status === 'ready') {
    actions.append(playButton(m));
    if (m.position) actions.append(button('Start Over', () => {
      saving = saving.then(() => update(m, 'progress', 'DELETE'));
      play(m, 0);
    }, 'restart'));
  } else if (m.status === 'failed') {
    if (m.error) article.append(element('p', '', m.error));
    actions.append(button('Try Again', () => prepare(m, false), 'restart', 'primary'));
  } else if (playWhenReady) {
    actions.append(button('Cancel Autoplay', () => { playWhenReady = null; showDetails(id); }, 'close'));
  } else {
    actions.append(button('Play When Ready', () => prepare(m, true), 'play', 'primary'));
    if (m.status === 'needs_prep' || (m.status === 'queued' && m.queuePosition > 1)) {
      actions.append(button(m.status === 'queued' ? 'Prepare Next' : 'Prepare Movie', () => prepare(m, false), 'restart'));
    }
  }
  if (m.trailerURL) {
    const trailer = element('a', 'glass', 'Trailer');
    trailer.href = m.trailerURL;
    trailer.target = '_blank';
    trailer.rel = 'noopener';
    actions.append(trailer);
  }
  const watched = m.watched && !m.position;
  actions.append(button(watched ? 'Mark as Unwatched' : 'Mark as Watched',
    () => update(m, 'progress', watched ? 'DELETE' : 'PUT', {watched:true}), watched ? 'restart' : 'check'));
  const error = element('p');
  error.id = 'detail-error';
  error.setAttribute('role','alert');
  article.append(actions, error);
  if (m.overview) article.append(element('p', 'overview', m.overview));
  if (startNow && details.open) {
    playWhenReady = null;
    play(m);
  }
  if (!details.open) {
    details.showModal();
    details.scrollTop = 0;
  } else if (focusIndex >= 0) {
    actions.children[Math.min(focusIndex, actions.childElementCount - 1)].focus({preventScroll:true});
  }
}

// Serialize writes so a slow progress report cannot overwrite a later pause or finish.
function save(watched = false) {
  if (!playing || !Number.isFinite(video.duration) || (!watched && video.currentTime < 15)) return;
  lastSaved = Date.now();
  const id = playing.id;
  const body = JSON.stringify({position:video.currentTime, duration:video.duration, watched});
  saving = saving.then(() => api('/' + id + '/progress', {
    method:'PUT', headers:{'Content-Type':'application/json'}, body, keepalive:true
  })).catch(() => report('Couldn’t save your place.'));
}

function play(m, start = m.position) {
  clearTimeout(timer);
  request++;
  playing = m;
  lastSaved = Date.now();
  $('#player p').hidden = true;
  video.src = m.streamURL + (start ? '#t=' + Math.floor(start) : '');
  player.showModal();
  video.play().catch(error => {
    if (error.name === 'NotAllowedError' && playing === m) {
      player.close();
      report('Ready to watch. Press Play to start in this browser.');
    }
    if (error.name === 'NotSupportedError') $('#player p').hidden = false;
  });
}

video.ontimeupdate = () => { if (Date.now() - lastSaved > 10000) save(); };
video.onpause = () => { if (!video.ended) save(); };
video.onended = () => save(true);
video.onerror = () => { if (playing) $('#player p').hidden = false; };
window.addEventListener('pagehide', () => save(video.ended));
player.onclose = async () => {
  if (!video.ended) save();
  playing = null;
  video.pause();
  video.removeAttribute('src');
  video.load();
  await saving;
  await load();
};
details.onclose = () => {
  // A refresh while watching can replace the episode row that opened this dialog.
  if (series.open) {
    const rows = Array.from(series.querySelectorAll('.episode'));
    rows.find(row => row.dataset.episode === selected)?.focus({preventScroll:true});
  }
  selected = null;
  playWhenReady = null;
};
for (const modal of [series, details, player]) {
  modal.querySelector('.dismiss').onclick = () => modal.close();
  modal.onclick = e => { if (e.target === modal) modal.close(); };
}
$('#reload').onclick = load;
load();
