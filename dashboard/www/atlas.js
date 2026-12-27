document.documentElement.lang = 'en';
const root = document.documentElement;
const mode = document.querySelector('#mode');
const preference = matchMedia('(prefers-color-scheme: dark)');
function theme(dark) {
  root.dataset.bsTheme = dark ? 'dark' : 'light';
  mode.setAttribute('aria-pressed', String(dark));
  if (window.Shiny?.shinyapp?.isConnected()) Shiny.setInputValue('dark', dark);
}
let saved;
try { saved = localStorage.getItem('atlas-theme'); } catch {}
theme(saved ? saved === 'dark' : preference.matches);
mode.onclick = () => {
  theme(root.dataset.bsTheme !== 'dark');
  saved = root.dataset.bsTheme;
  try { localStorage.setItem('atlas-theme', saved); } catch {}
};
preference.onchange = e => { if (!saved) theme(e.matches); };

function showView(focus) {
  const target = document.getElementById(location.hash.slice(1));
  const id = target?.classList.contains('view') ? target.id : 'overview';
  document.querySelectorAll('.view').forEach(v => v.hidden = v.id !== id);
  document.querySelectorAll('nav a').forEach(a => {
    if (a.hash === '#' + id) a.setAttribute('aria-current', 'page');
    else a.removeAttribute('aria-current');
  });
  const title = document.querySelector('#' + id + ' h1');
  document.title = title.textContent + ' | OpenAir Atlas';
  if (focus) title.focus({preventScroll:true});
  window.scrollTo(0,0);
  $(title).trigger("shown");
  window.dispatchEvent(new Event('resize'));
}
showView(false);
window.addEventListener('hashchange', () => {
  if (location.hash !== '#content') showView(true);
});
document.querySelector('.skip').onclick = e => {
  e.preventDefault();
  document.querySelector('main').focus();
};
document.addEventListener('change', e => {
  if (e.target.name === 'states') {
    const full = document.querySelectorAll('[name=states]:checked').length >= 6;
    document.querySelectorAll('[name=states]').forEach(box => box.disabled = full && !box.checked);
  }
});
$(document).on('shiny:connected', () => {
  setTimeout(() => theme(root.dataset.bsTheme === "dark"), 0);
  Shiny.addCustomMessageHandler('county', message => location.hash = 'local');
});
// Shiny renders table and map nodes after the initial page load.
const plotNames = {
  comparison:'Annual percentage above 100 by state. Values follow the chart.',
  daily:'Daily air quality index. Daily readings follow both charts.',
  calendar:'AQI category by day. Daily readings follow the chart.',
  national:'Daily counts by pollutant. Totals follow the chart.',
  by_year:'Annual totals by pollutant. See daily and annual totals above.',
  coverage:'Distribution of county coverage. Values follow the chart.'
};
new MutationObserver(() => {
  for (const [id,text] of Object.entries(plotNames)) {
    const image = document.querySelector('#'+id+' img');
    if (image) image.alt = text;
  }
  document.querySelectorAll('table th').forEach(th => th.scope = 'col');
  document.querySelectorAll('.leaflet-control-zoom a').forEach(a => a.tabIndex = 0);
  document.querySelectorAll('.leaflet-control-zoom a span').forEach(s => s.setAttribute('aria-hidden','true'));
  const map = document.querySelector('#map');
  map.setAttribute('role','region');
  map.setAttribute('aria-label','County map. Use arrow keys to pan and plus or minus to zoom. Map values are available by state below.');
}).observe(document.body,{childList:true,subtree:true});

// Advance only through consecutive archive dates. Never imply continuity across gaps.
const play = document.querySelector('#hms_play');
if (play) {
  const day = document.querySelector('#hms_day');
  const smokeMap = document.querySelector('#hms_map');
  smokeMap.setAttribute('role','region');
  smokeMap.setAttribute('aria-label','Smoke and county AQI map. Arrow keys pan, plus and minus zoom. County data follows the map.');
  let timer;
  function pauseSmoke() {
    clearInterval(timer);
    timer = null;
    play.textContent = 'Play daily maps';
    play.setAttribute('aria-pressed','false');
  }
  play.onclick = () => {
    if (timer) return pauseSmoke();
    play.textContent = 'Pause daily maps';
    play.setAttribute('aria-pressed','true');
    timer = setInterval(() => {
      const next = day.options[day.selectedIndex+1];
      if (!next || Date.parse(next.value)-Date.parse(day.value) !== 86400000) return pauseSmoke();
      if (document.documentElement.classList.contains('shiny-busy')) return;
      day.value = next.value;
      day.dispatchEvent(new Event('change',{bubbles:true}));
    }, 1800);
  };
  window.addEventListener('hashchange',pauseSmoke);
  document.addEventListener('visibilitychange',pauseSmoke);
}
