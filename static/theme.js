(function () {
	var STORAGE_KEY = 'novella-theme';
	var mediaQuery = window.matchMedia ? window.matchMedia('(prefers-color-scheme: light)') : null;

	function readSavedTheme() {
		try {
			var value = localStorage.getItem(STORAGE_KEY);
			if (value === 'mocha' || value === 'latte') {
				return value;
			}
		} catch (e) {}
		return null;
	}

	function resolveSystemTheme() {
		if (mediaQuery && mediaQuery.matches) {
			return 'latte';
		}
		return 'mocha';
	}

	function syncControls(theme) {
		var selects = document.querySelectorAll('[data-theme-select]');
		for (var i = 0; i < selects.length; i += 1) {
			selects[i].value = theme;
		}
		var toggles = document.querySelectorAll('[data-theme-toggle]');
		var nextLabel = theme === 'latte' ? 'Switch to Dark Mode (Catppuccin Mocha)' : 'Switch to Light Mode (Catppuccin Latte)';
		var pressed = theme === 'latte' ? 'true' : 'false';
		for (var j = 0; j < toggles.length; j += 1) {
			toggles[j].setAttribute('aria-label', nextLabel);
			toggles[j].setAttribute('title', nextLabel);
			toggles[j].setAttribute('aria-pressed', pressed);
		}
	}

	function applyTheme(theme) {
		var normalized = theme === 'latte' ? 'latte' : 'mocha';
		document.documentElement.setAttribute('data-theme', normalized);
		syncControls(normalized);
	}

	function saveAndApplyTheme(theme) {
		var normalized = theme === 'latte' ? 'latte' : 'mocha';
		try {
			localStorage.setItem(STORAGE_KEY, normalized);
		} catch (e) {}
		applyTheme(normalized);
	}

	var current = readSavedTheme() || resolveSystemTheme();
	applyTheme(current);

	var themeSelects = document.querySelectorAll('[data-theme-select]');
	for (var s = 0; s < themeSelects.length; s += 1) {
		themeSelects[s].addEventListener('change', function (ev) {
			saveAndApplyTheme(ev.target.value);
		});
	}

	var themeToggles = document.querySelectorAll('[data-theme-toggle]');
	for (var b = 0; b < themeToggles.length; b += 1) {
		themeToggles[b].addEventListener('click', function () {
			var active = document.documentElement.getAttribute('data-theme');
			saveAndApplyTheme(active === 'latte' ? 'mocha' : 'latte');
		});
	}

	if (mediaQuery) {
		var handleSystemChange = function (ev) {
			if (readSavedTheme() !== null) {
				return;
			}
			applyTheme(ev.matches ? 'latte' : 'mocha');
		};
		if (mediaQuery.addEventListener) {
			mediaQuery.addEventListener('change', handleSystemChange);
		} else if (mediaQuery.addListener) {
			mediaQuery.addListener(handleSystemChange);
		}
	}

	window.addEventListener('storage', function (ev) {
		if (ev.key !== STORAGE_KEY) {
			return;
		}
		var saved = readSavedTheme();
		applyTheme(saved || resolveSystemTheme());
	});

	var menu = document.getElementById('user-menu');
	var trigger = document.getElementById('user-menu-trigger');
	var panel = document.getElementById('user-menu-panel');
	if (!menu || !trigger || !panel) {
		return;
	}

	function setMenuOpen(open) {
		panel.hidden = !open;
		trigger.setAttribute('aria-expanded', open ? 'true' : 'false');
	}

	trigger.addEventListener('click', function () {
		setMenuOpen(panel.hidden);
	});

	document.addEventListener('click', function (ev) {
		if (!panel.hidden && !menu.contains(ev.target)) {
			setMenuOpen(false);
		}
	});

	document.addEventListener('keydown', function (ev) {
		if (ev.key === 'Escape' && !panel.hidden) {
			setMenuOpen(false);
			trigger.focus();
		}
	});
})();
