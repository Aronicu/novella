(function () {
	var saved = null;
	try {
		saved = localStorage.getItem('novella-theme');
	} catch (e) {}
	var theme = (saved === 'mocha' || saved === 'latte') ? saved : (window.matchMedia && window.matchMedia('(prefers-color-scheme: light)').matches ? 'latte' : 'mocha');
	document.documentElement.setAttribute('data-theme', theme);
})();
