(function () {
  var d = window.WATERFALL || { rows: [] };
  var rows = d.rows || [];
  var $ = function (id) { return document.getElementById(id); };
  $('meta').textContent = rows.length + ' open leaves in ' + d.waves + ' waves; ' + d.openTickets +
    ' open tickets; generated ' + d.generated + '. Wave 0 can start now; later waves start when earlier ones finish.';
  var repos = Array.from(new Set(rows.map(function (r) { return r.repo; }))).sort();
  repos.forEach(function (r) { var o = document.createElement('option'); o.value = r; o.textContent = r; $('repo').appendChild(o); });
  for (var w = 0; w < d.waves; w++) { var o = document.createElement('option'); o.value = String(w); o.textContent = 'Wave ' + w; $('wave').appendChild(o); }
  function esc(s) { return String(s == null ? '' : s).replace(/[&<>"]/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]; }); }
  function render() {
    var q = $('q').value.toLowerCase(), repo = $('repo').value, wave = $('wave').value;
    var shown = rows.filter(function (r) {
      return (!repo || r.repo === repo) && (wave === '' || String(r.wave) === wave) &&
        (!q || (r.id + ' ' + r.name).toLowerCase().indexOf(q) >= 0);
    });
    var groups = {};
    shown.forEach(function (r) { (groups[r.wave] = groups[r.wave] || []).push(r); });
    var html = '';
    Object.keys(groups).map(Number).sort(function (a, b) { return a - b; }).forEach(function (w) {
      html += '<h2>Wave ' + w + ' (' + groups[w].length + ')</h2><div class="table"><table><thead><tr>' +
        '<th>Repo</th><th>Ticket</th><th>Level</th><th>Name</th><th>Priority</th><th>Waits for</th></tr></thead><tbody>';
      groups[w].forEach(function (r) {
        var req = Array.isArray(r.requires) ? r.requires : (r.requires ? [r.requires] : []);
        html += '<tr><td>' + esc(r.repo) + '</td><td class="id">' + esc(r.id) + '</td><td>' + esc(r.level) +
          '</td><td>' + esc(r.name) + '</td><td>' + esc(r.priority) + '</td><td class="waits">' + esc(req.join(', ')) + '</td></tr>';
      });
      html += '</tbody></table></div>';
    });
    $('out').innerHTML = html || '<p>Nothing matches.</p>';
  }
  ['q', 'repo', 'wave'].forEach(function (id) { $(id).addEventListener('input', render); });
  render();
})();
