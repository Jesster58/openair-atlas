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
