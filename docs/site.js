const mode = document.querySelector('#mode');
function setDark(dark) {
  document.documentElement.classList.toggle('dark', dark);
  mode.setAttribute('aria-pressed',String(dark));
}
let saved;
try { saved = localStorage.getItem('oa-theme'); } catch {}
setDark(saved ? saved === 'dark' : matchMedia('(prefers-color-scheme: dark)').matches);
mode.hidden = false;
mode.onclick = () => {
  const dark = !document.documentElement.classList.contains('dark');
  setDark(dark);
  try { localStorage.setItem('oa-theme',dark ? 'dark' : 'light'); } catch {}
};
async function load() {
  const response = await fetch('counties.json');
  if (!response.ok) throw Error('County data unavailable');
  const records = await response.json();
  const query = document.querySelector('#query');
  const body = document.querySelector('tbody');
  function filter() {
    const term = query.value.trim().toLowerCase();
    const rows = records.filter(r => r.label.toLowerCase().includes(term) &&
      (!/^[a-z]{2}$/.test(term) || r.label.toLowerCase().endsWith(', '+term)));
    const fragment = document.createDocumentFragment();
    for (const r of rows) {
      const tr = document.createElement('tr');
      const name = document.createElement('th');
      name.scope = 'row';
      name.textContent = r.label;
      tr.append(name);
      for (const n of [r.days_reported,r.days_usg_plus,r.median_aqi,r.max_aqi]) {
        tr.insertCell().textContent = n;
      }
      fragment.append(tr);
    }
    body.replaceChildren(fragment);
    document.querySelector('#status').textContent = rows.length + ' of ' + records.length + ' counties shown';
  }
  query.oninput = filter;
  filter();
  document.querySelector('#search').hidden = false;
}
load().catch(() => {
  document.querySelector('#search').textContent = 'Search is unavailable. Use the county download below.';
  document.querySelector('#search').hidden = false;
});
