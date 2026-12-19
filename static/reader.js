(function () {
	window.addEventListener('pageshow', function (event) {
		if (event.persisted) {
			window.location.reload();
		}
	});

	const main = document.getElementById('reader-page');
	const tocBox = document.getElementById('reader-toc');
	const tocDetails = tocBox ? tocBox.querySelector('details') : null;
	const tocNav = tocBox ? tocBox.querySelector('.reader-toc-nav') : null;
	const tocCurrent = tocNav ? tocNav.querySelector('.reader-toc-link.current') : null;
	const tocToggle = document.getElementById('reader-toc-toggle');
	const tocFab = document.getElementById('reader-toc-fab');
	const tocClose = document.getElementById('reader-toc-close');
	const tocBackdrop = document.getElementById('reader-toc-backdrop');
	const stickyBar = document.getElementById('reader-sticky-bar');
	const readerHeader = document.getElementById('reader-header');
	const readerContent = document.getElementById('reader-content');
	const desktopMq = window.matchMedia('(min-width: 1280px)');
	let headerOutOfView = false;

	const backSeriesKey = 'novella-reader-back-series';
	const seriesLink = readerHeader ? readerHeader.querySelector('.reader-series a[href]') : null;
	let seriesPath = '';
	if (seriesLink) {
		try {
			seriesPath = new URL(seriesLink.href, window.location.origin).pathname;
		} catch (e) {}
	}
	let backedBySeries = false;
	let navigatingToChapter = false;
	let beforeChapterNavigate = null;

	function syncBackSeriesState() {
		if (!seriesPath) {
			return;
		}
		let sameOrigin = false;
		let refPath = '';
		if (document.referrer) {
			try {
				const refUrl = new URL(document.referrer);
				if (refUrl.origin === window.location.origin) {
					sameOrigin = true;
					refPath = refUrl.pathname;
				}
			} catch (e) {}
		}
		if (sameOrigin && refPath === seriesPath && window.history.length > 1) {
			backedBySeries = true;
			try {
				sessionStorage.setItem(backSeriesKey, seriesPath);
			} catch (e) {}
			return;
		}
		if (sameOrigin && refPath.indexOf('/read/') === 0 && window.history.length > 1) {
			try {
				backedBySeries = sessionStorage.getItem(backSeriesKey) === seriesPath;
			} catch (e) {
				backedBySeries = false;
			}
			return;
		}
		backedBySeries = false;
		try {
			sessionStorage.removeItem(backSeriesKey);
		} catch (e) {}
	}

	function isReaderChapterLink(link) {
		if (link.matches('a.reader-prev, a.reader-next, a.reader-toc-link')) {
			return true;
		}
		if (!readerContent || !readerContent.contains(link)) {
			return false;
		}
		try {
			const targetUrl = new URL(link.href, window.location.href);
			return targetUrl.origin === window.location.origin && targetUrl.pathname.indexOf('/read/') === 0;
		} catch (e) {
			return false;
		}
	}

	function navigateChapter(href) {
		if (backedBySeries || !seriesPath) {
			window.location.replace(href);
			return;
		}
		try {
			history.replaceState(null, '', seriesPath);
			backedBySeries = true;
			try {
				sessionStorage.setItem(backSeriesKey, seriesPath);
			} catch (e) {}
			window.location.assign(href);
		} catch (e) {
			window.location.replace(href);
		}
	}

	syncBackSeriesState();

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

	function syncFloatingVisibility() {
		const isDrawerOpen = document.body.classList.contains('reader-toc-drawer-open');
		const showFloating = !desktopMq.matches && headerOutOfView && !isDrawerOpen;
		if (tocFab) {
			tocFab.hidden = !showFloating;
		}
		if (stickyBar) {
			stickyBar.hidden = !showFloating;
		}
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
		syncFloatingVisibility();
		requestAnimationFrame(scrollCurrentTocIntoView);
	}

	function closeTocDrawer() {
		document.body.classList.remove('reader-toc-drawer-open');
		if (tocBackdrop) {
			tocBackdrop.hidden = true;
		}
		setDrawerExpanded(false);
		syncFloatingVisibility();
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
			syncFloatingVisibility();
		});
	}
	if (readerHeader && (tocFab || stickyBar) && 'IntersectionObserver' in window) {
		const observer = new IntersectionObserver(function (entries) {
			if (entries.length > 0) {
				headerOutOfView = !entries[0].isIntersecting;
				syncFloatingVisibility();
			}
		}, { threshold: 0 });
		observer.observe(readerHeader);
	}

	if (main) {
		main.addEventListener('click', function (ev) {
			if (ev.defaultPrevented || ev.button !== 0 || ev.metaKey || ev.ctrlKey || ev.shiftKey || ev.altKey) {
				return;
			}
			const backLink = ev.target.closest('a#reader-sticky-back');
			if (backLink) {
				if (backedBySeries) {
					ev.preventDefault();
					window.history.back();
				}
				return;
			}
			const topLink = ev.target.closest('a.reader-top');
			if (topLink) {
				ev.preventDefault();
				window.scrollTo(0, 0);
				if (window.location.hash) {
					try {
						history.replaceState(history.state, '', window.location.pathname + window.location.search);
					} catch (e) {}
				}
				return;
			}
			const link = ev.target.closest('a[href]');
			if (!link || (link.target && link.target !== '_self')) {
				return;
			}
			if (!isReaderChapterLink(link)) {
				return;
			}
			ev.preventDefault();
			try {
				const targetUrl = new URL(link.href, window.location.href);
				if (targetUrl.origin === window.location.origin && targetUrl.pathname === window.location.pathname && targetUrl.search === window.location.search && targetUrl.hash) {
					window.location.replace(link.href);
					return;
				}
			} catch (e) {}
			if (beforeChapterNavigate) {
				beforeChapterNavigate(link);
			}
			navigatingToChapter = true;
			navigateChapter(link.href);
		});
	}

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
		const topOffset = (stickyBar && !stickyBar.hidden) ? stickyBar.offsetHeight + 16 : 16;
		for (let i = 0; i < paras.length; i += 1) {
			if (paras[i].getBoundingClientRect().bottom > topOffset) {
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

	beforeChapterNavigate = function (link) {
		if (link.classList.contains('reader-next') && !isCompleted && !manualUnchecked) {
			isCompleted = true;
			sendProgress(getCurrentParagraphId(), true, true);
			return;
		}
		if (hasUserScrolled) {
			flushProgress(true);
		}
	};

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
		if (nextLink && !navigatingToChapter && !isCompleted && !manualUnchecked) {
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
		if (paraId && !navigatingToChapter) {
			try {
				history.replaceState(history.state, '', '#' + paraId);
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
		if (document.visibilityState === 'hidden' && hasUserScrolled && !navigatingToChapter) {
			flushProgress(true);
		}
	});

	window.addEventListener('pagehide', function () {
		if (hasUserScrolled && !navigatingToChapter) {
			flushProgress(true);
		}
	});
})();
