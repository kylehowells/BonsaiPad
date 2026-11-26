(() => {
  const cells = [...document.querySelectorAll('.cell')];
  const reset = document.querySelector('#reset');
  if (cells.length !== 9 || !reset) return JSON.stringify({skipped:true, title:document.title});
  const marks = () => cells.map(cell => cell.textContent.trim());
  const status = () => document.querySelector('#status').textContent;
  reset.click();
  cells[0].click();
  const firstMove = marks()[0] === 'X' && /O/.test(status());
  cells[0].click();
  const occupiedCellBlocked = marks()[0] === 'X' && /O/.test(status());
  [3,1,4,2].forEach(index => cells[index].click());
  const winStatus = status();
  const winner = /X.*wins/i.test(winStatus) && document.querySelectorAll('.cell.won').length === 3;
  const scoreX = document.querySelector('#scoreX').textContent;
  cells[8].click();
  const gameOverBlocked = marks()[8] === '';
  reset.click();
  const resetWorked = marks().every(mark => mark === '') && /X/.test(status());
  [0,1,2,4,3,5,7,6,8].forEach(index => cells[index].click());
  const drawStatus = status();
  const drawWorked = /draw/i.test(drawStatus) && marks().every(Boolean);
  const scoreDraw = document.querySelector('#scoreD').textContent;
  reset.click();
  const report = {title:document.title, url:location.href, firstMove, occupiedCellBlocked, winner,
    winStatus, scoreX, gameOverBlocked, resetWorked, drawWorked, drawStatus, scoreDraw,
    externalResources:performance.getEntriesByType('resource').filter(resource=>!resource.name.startsWith(location.origin)).map(resource=>resource.name)};
  report.passed = firstMove && occupiedCellBlocked && winner && gameOverBlocked && resetWorked && drawWorked && scoreX === '1' && scoreDraw === '1' && report.externalResources.length === 0;
  console.log('GAME_SMOKE_TEST', JSON.stringify(report));
  return JSON.stringify(report);
})();
