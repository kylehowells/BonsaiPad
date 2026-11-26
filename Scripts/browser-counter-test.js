(() => {
  if (!decodeURIComponent(location.pathname).includes('/Speed Check/')) return JSON.stringify({skipped:true,url:location.href});
  try {
    const button = document.querySelector('button');
    if (!button) throw new Error('No counter button');
    const before = document.body.innerText;
    button.click();
    const after = document.body.innerText;
    button.click();
    const afterSecond = document.body.innerText;
    const passed = before !== after && after !== afterSecond;
    return JSON.stringify({passed,before,after,afterSecond,url:location.href,resources:performance.getEntriesByType('resource').map(x=>x.name)});
  } catch (error) { return JSON.stringify({passed:false,error:String(error),url:location.href}); }
})();
