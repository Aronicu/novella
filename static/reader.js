(function () {
	window.addEventListener('pageshow', function (event) {
		if (event.persisted) {
			window.location.reload();
		}
	});

	const tocBox = document.getElementById('reader-toc');
	const tocDetails = tocBox ? tocBox.querySelector('details') : null;
	const tocNav = tocBox ? tocBox.querySelector('.reader-toc-nav') : null;
	const tocCurrent = tocNav ? tocNav.querySelector('.reader-toc-link.current') : null;
	const tocToggle = document.getElementById('reader-toc-toggle');
	const tocFab = document.getElementById('reader-toc-fab');
	const tocClose = document.getElementById('reader-toc-close');
	const tocBackdrop = document.getElementById('reader-toc-backdrop');
	const readerHeader = document.getElementById('reader-header');
	const desktopMq = window.matchMedia('(min-width: 1280px)');
	let headerOutOfView = false;

	function scrollCurrentTocIntoView() {
		if (!tocDetails || !tocDetails.open || !tocNav || !tocCurrent) {
			return;
		}
		const navRect = tocNav.getBoundingClientRect();
		const itemRect = tocCurrent.getBoundingClientRect();
		if (itemRect.top < navRect.top + 8 || itemRect.bottom > navRect.bottom - 8) {
			tocNav.scrollTop += (itemRect.top - navRect.top) - (tocNav.clientHeight - itemRect.height) / 2;
		}
	}

	function syncFabVisibility() {
		if (!tocFab) {
			return;
		}
		const isDrawerOpen = document.body.classList.contains('reader-toc-drawer-open');
		tocFab.hidden = desktopMq.matches || !headerOutOfView || isDrawerOpen;
	}

	function setDrawerExpanded(expanded) {
		const val = expanded ? 'true' : 'false';
		if (tocToggle) {
			tocToggle.setAttribute('aria-expanded', val);
		}
		if (tocFab) {
			tocFab.setAttribute('aria-expanded', val);
		}
	}

	function openTocDrawer() {
		if (!tocBox || desktopMq.matches) {
			return;
		}
		if (tocDetails && !tocDetails.open) {
			tocDetails.open = true;
		}
		document.body.classList.add('reader-toc-drawer-open');
		if (tocBackdrop) {
			tocBackdrop.hidden = false;
		}
		setDrawerExpanded(true);
		syncFabVisibility();
		requestAnimationFrame(scrollCurrentTocIntoView);
	}

	function closeTocDrawer() {
		document.body.classList.remove('reader-toc-drawer-open');
		if (tocBackdrop) {
			tocBackdrop.hidden = true;
		}
		setDrawerExpanded(false);
		syncFabVisibility();
	}

	if (tocDetails) {
		try {
			if (desktopMq.matches && localStorage.getItem('novella-reader-toc-open') === '0') {
				tocDetails.open = false;
			}
		} catch (e) {}
		tocDetails.addEventListener('toggle', function () {
			if (desktopMq.matches) {
				try {
					localStorage.setItem('novella-reader-toc-open', tocDetails.open ? '1' : '0');
				} catch (e) {}
			}
			scrollCurrentTocIntoView();
		});
	}
	scrollCurrentTocIntoView();

	if (tocToggle) {
		tocToggle.addEventListener('click', openTocDrawer);
	}
	if (tocFab) {
		tocFab.addEventListener('click', openTocDrawer);
	}
	if (tocClose) {
		tocClose.addEventListener('click', closeTocDrawer);
	}
	if (tocBackdrop) {
		tocBackdrop.addEventListener('click', closeTocDrawer);
	}
	if (tocNav) {
		tocNav.addEventListener('click', function (ev) {
			if (!desktopMq.matches && ev.target.closest('a.reader-toc-link')) {
				closeTocDrawer();
			}
		});
	}
	document.addEventListener('keydown', function (ev) {
		if (ev.key === 'Escape' && document.body.classList.contains('reader-toc-drawer-open')) {
			closeTocDrawer();
		}
	});
	if (desktopMq.addEventListener) {
		desktopMq.addEventListener('change', function (ev) {
			if (ev.matches) {
				closeTocDrawer();
				try {
					if (tocDetails) {
						tocDetails.open = localStorage.getItem('novella-reader-toc-open') !== '0';
					}
				} catch (e) {}
			} else if (tocDetails) {
				tocDetails.open = true;
			}
			syncFabVisibility();
		});
	}
	if (readerHeader && tocFab && 'IntersectionObserver' in window) {
		const observer = new IntersectionObserver(function (entries) {
			if (entries.length > 0) {
				headerOutOfView = !entries[0].isIntersecting;
				syncFabVisibility();
			}
		}, { threshold: 0 });
		observer.observe(readerHeader);
	}

	const main = document.getElementById('reader-page');
	if (!main || main.dataset.loggedIn !== 'true') {
		return;
	}

	const volumeId = main.dataset.volumeId;
	const chapter = main.dataset.chapter;
	if (!volumeId || !chapter || chapter === '0') {
		return;
	}

	let isCompleted = main.dataset.completed === 'true';
	const paras = Array.from(document.querySelectorAll('#reader-content p[id]'));
	let lastSentPara = window.location.hash ? decodeURIComponent(window.location.hash.slice(1)) : '';
	let lastSentCompleted = isCompleted;
	let manualUnchecked = false;
	let hasUserScrolled = false;
	let ready = false;
	let debounceTimer = null;

	setTimeout(function () {
		ready = true;
	}, 300);

	function getCurrentParagraphId() {
		if (paras.length === 0) {
			return '';
		}
		for (let i = 0; i < paras.length; i += 1) {
			if (paras[i].getBoundingClientRect().bottom > 16) {
				return paras[i].id;
			}
		}
		return paras[paras.length - 1].id;
	}

	function isNearBottom() {
		return document.documentElement.scrollHeight > window.innerHeight + 80 &&
			window.scrollY + window.innerHeight >= document.documentElement.scrollHeight - 120;
	}

	function syncReaderCompleteUi(completed) {
		const btn = document.querySelector('#reader-complete-control button');
		if (btn) {
			if (completed) {
				btn.classList.add('completed');
				btn.setAttribute('aria-pressed', 'true');
			} else {
				btn.classList.remove('completed');
				btn.setAttribute('aria-pressed', 'false');
			}
			const spans = btn.querySelectorAll('span');
			if (spans.length > 1) {
				spans[1].textContent = completed ? 'Completed' : 'Mark Chapter Completed';
			}
		}
		const currentTocLink = document.getElementById('reader-toc-link-' + chapter);
		if (currentTocLink) {
			currentTocLink.classList.toggle('completed', completed);
		}
	}

	function sendProgress(paraId, completed, useBeacon) {
		if (paraId === lastSentPara && completed === lastSentCompleted) {
			return;
		}
		lastSentPara = paraId;
		lastSentCompleted = completed;

		const params = new URLSearchParams();
		params.set('volume_id', volumeId);
		params.set('chapter', chapter);
		params.set('paragraph_id', paraId);
		params.set('completed', completed ? '1' : '0');

		if (useBeacon && navigator.sendBeacon) {
			navigator.sendBeacon('/progress/read', params);
			return;
		}

		fetch('/progress/read', {
			method: 'POST',
			body: params,
			keepalive: true
		}).catch(function () {});
	}

	main.addEventListener('click', function (ev) {
		const toggleBtn = ev.target.closest('.reader-complete-btn');
		if (toggleBtn) {
			const wasPressed = toggleBtn.getAttribute('aria-pressed') === 'true';
			if (wasPressed) {
				manualUnchecked = true;
				isCompleted = false;
				lastSentCompleted = false;
			} else {
				manualUnchecked = false;
				isCompleted = true;
				lastSentCompleted = true;
			}
			const currentTocLink = document.getElementById('reader-toc-link-' + chapter);
			if (currentTocLink) {
				currentTocLink.classList.toggle('completed', isCompleted);
			}
			return;
		}

		const nextLink = ev.target.closest('a.reader-next');
		if (nextLink && !isCompleted && !manualUnchecked) {
			isCompleted = true;
			sendProgress(getCurrentParagraphId(), true, true);
		}
	});

	function flushProgress(useBeacon) {
		if (debounceTimer !== null) {
			clearTimeout(debounceTimer);
			debounceTimer = null;
		}
		const paraId = getCurrentParagraphId();
		if (paraId) {
			try {
				history.replaceState(null, '', '#' + paraId);
			} catch (e) {}
		}
		if (!isCompleted && !manualUnchecked && isNearBottom()) {
			isCompleted = true;
			syncReaderCompleteUi(true);
		}
		sendProgress(paraId, isCompleted, useBeacon);
	}

	window.addEventListener('scroll', function () {
		if (!ready) {
			return;
		}
		hasUserScrolled = true;
		if (debounceTimer !== null) {
			clearTimeout(debounceTimer);
		}
		debounceTimer = setTimeout(function () {
			flushProgress(false);
		}, 250);
	}, { passive: true });

	document.addEventListener('visibilitychange', function () {
		if (document.visibilityState === 'hidden' && hasUserScrolled) {
			flushProgress(true);
		}
	});

	window.addEventListener('pagehide', function () {
		if (hasUserScrolled) {
			flushProgress(true);
		}
	});
})();
