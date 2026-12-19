(function () {
	var MAX_CONCURRENCY = 4;

	function formatBytes(bytes) {
		if (bytes < 1024) {
			return bytes + " B";
		}
		if (bytes < 1024 * 1024) {
			return (bytes / 1024).toFixed(1) + " KB";
		}
		if (bytes < 1024 * 1024 * 1024) {
			return (bytes / (1024 * 1024)).toFixed(1) + " MB";
		}
		return (bytes / (1024 * 1024 * 1024)).toFixed(2) + " GB";
	}

	function isAllowedNovelFile(name) {
		var lower = name.toLowerCase();
		return lower.endsWith(".epub") || lower.endsWith(".zip");
	}

	function naturalCompare(a, b) {
		var ia = 0;
		var ib = 0;
		while (ia < a.length && ib < b.length) {
			var ca = a.charCodeAt(ia);
			var cb = b.charCodeAt(ib);
			var da = ca >= 48 && ca <= 57;
			var db = cb >= 48 && cb <= 57;
			if (da && db) {
				var sa = ia;
				while (ia < a.length && a.charCodeAt(ia) >= 48 && a.charCodeAt(ia) <= 57) {
					ia += 1;
				}
				var sb = ib;
				while (ib < b.length && b.charCodeAt(ib) >= 48 && b.charCodeAt(ib) <= 57) {
					ib += 1;
				}
				var za = sa;
				while (za < ia && a.charCodeAt(za) === 48) {
					za += 1;
				}
				var zb = sb;
				while (zb < ib && b.charCodeAt(zb) === 48) {
					zb += 1;
				}
				var la = ia - za;
				var lb = ib - zb;
				if (la !== lb) {
					return la - lb;
				}
				for (var k = 0; k < la; k += 1) {
					var diff = a.charCodeAt(za + k) - b.charCodeAt(zb + k);
					if (diff !== 0) {
						return diff;
					}
				}
			} else {
				var c1 = a.charAt(ia).toLowerCase();
				var c2 = b.charAt(ib).toLowerCase();
				if (c1 !== c2) {
					return c1 < c2 ? -1 : 1;
				}
				ia += 1;
				ib += 1;
			}
		}
		if (ia !== a.length || ib !== b.length) {
			return ia === a.length ? -1 : 1;
		}
		if (a === b) {
			return 0;
		}
		return a < b ? -1 : 1;
	}

	function xhrUploadFile(url, file, onProgress) {
		return new Promise(function (resolve, reject) {
			var xhr = new XMLHttpRequest();
			xhr.open("POST", url, true);
			xhr.setRequestHeader("Content-Type", file.type || "application/octet-stream");
			xhr.upload.onprogress = function (ev) {
				if (onProgress) {
					onProgress(ev.loaded, ev.lengthComputable ? ev.total : file.size);
				}
			};
			xhr.onload = function () {
				var parsed = null;
				try {
					parsed = JSON.parse(xhr.responseText);
				} catch (e) {
					parsed = null;
				}
				if (xhr.status >= 200 && xhr.status < 300 && parsed && parsed.ok) {
					resolve(parsed);
					return;
				}
				var msg = (parsed && parsed.error) ? parsed.error : ("Upload failed (" + xhr.status + ")");
				reject(new Error(msg));
			};
			xhr.onerror = function () {
				reject(new Error("Network error while uploading " + file.name));
			};
			xhr.onabort = function () {
				reject(new Error("Upload cancelled."));
			};
			xhr.send(file);
		});
	}

	function postJson(url, payload) {
		return fetch(url, {
			method: "POST",
			headers: { "Content-Type": "application/json" },
			body: JSON.stringify(payload)
		}).then(function (res) {
			return res.json().catch(function () {
				return { ok: false, error: "Request failed (" + res.status + ")" };
			});
		});
	}

	function createUploadSession(seriesId) {
		var url = "/admin/uploads";
		if (seriesId && seriesId > 0) {
			url += "?series_id=" + encodeURIComponent(String(seriesId));
		}
		return fetch(url, { method: "POST" }).then(function (res) {
			return res.json().then(function (data) {
				if (!res.ok || !data.ok) {
					throw new Error(data.error || "Failed to start upload.");
				}
				return data;
			});
		});
	}

	function uploadFilesParallel(uploadId, files, onProgressUpdate) {
		var list = [];
		for (var i = 0; i < files.length; i += 1) {
			list.push(files[i]);
		}
		var totalBytes = 0;
		var loadedPerFile = [];
		for (var j = 0; j < list.length; j += 1) {
			totalBytes += list[j].size;
			loadedPerFile.push(0);
		}
		var startedAt = Date.now();
		var completedFiles = 0;
		var nextIndex = 0;
		var results = new Array(list.length);
		var firstErr = null;

		function emitProgress(phaseText) {
			var loaded = 0;
			for (var k = 0; k < loadedPerFile.length; k += 1) {
				loaded += loadedPerFile[k];
			}
			var pct = totalBytes > 0 ? Math.min(100, Math.round((loaded / totalBytes) * 100)) : 100;
			var elapsedSec = Math.max(0.05, (Date.now() - startedAt) / 1000);
			var speed = loaded / elapsedSec;
			if (onProgressUpdate) {
				onProgressUpdate({
					pct: pct,
					loaded: loaded,
					total: totalBytes,
					completed: completedFiles,
					count: list.length,
					speed: speed,
					phase: phaseText
				});
			}
		}

		function worker() {
			return new Promise(function (resolve) {
				function step() {
					if (firstErr || nextIndex >= list.length) {
						resolve();
						return;
					}
					var idx = nextIndex;
					nextIndex += 1;
					var file = list[idx];
					var url = "/admin/uploads/" + encodeURIComponent(uploadId) + "/file?name=" + encodeURIComponent(file.name);
					xhrUploadFile(url, file, function (loaded) {
						loadedPerFile[idx] = Math.min(file.size, loaded);
						var phase = loaded >= file.size ? "Extracting & indexing..." : "Uploading...";
						emitProgress(phase);
					}).then(function (resp) {
						loadedPerFile[idx] = file.size;
						completedFiles += 1;
						results[idx] = resp;
						emitProgress(completedFiles < list.length ? "Uploading..." : "Finishing...");
						step();
					}).catch(function (err) {
						if (!firstErr) {
							firstErr = err;
						}
						resolve();
					});
				}
				step();
			});
		}

		emitProgress("Uploading...");
		var workerCount = Math.min(MAX_CONCURRENCY, list.length);
		var workers = [];
		for (var w = 0; w < workerCount; w += 1) {
			workers.push(worker());
		}

		return Promise.all(workers).then(function () {
			if (firstErr) {
				throw firstErr;
			}
			return results;
		});
	}

	function bindDropzone(zone, input, onFiles) {
		zone.addEventListener("click", function () {
			input.value = "";
			input.click();
		});
		zone.addEventListener("keydown", function (ev) {
			if (ev.key === "Enter" || ev.key === " ") {
				ev.preventDefault();
				input.value = "";
				input.click();
			}
		});
		input.addEventListener("change", function () {
			if (input.files && input.files.length > 0) {
				onFiles(input.files);
			}
		});
		zone.addEventListener("dragover", function (ev) {
			ev.preventDefault();
			zone.classList.add("drag-over");
		});
		zone.addEventListener("dragleave", function () {
			zone.classList.remove("drag-over");
		});
		zone.addEventListener("drop", function (ev) {
			ev.preventDefault();
			zone.classList.remove("drag-over");
			if (ev.dataTransfer && ev.dataTransfer.files && ev.dataTransfer.files.length > 0) {
				onFiles(ev.dataTransfer.files);
			}
		});
	}

	function renderProgress(statusEl, fillEl, metaEl, info) {
		statusEl.hidden = false;
		fillEl.style.width = info.pct + "%";
		metaEl.textContent = info.phase + " " + info.completed + "/" + info.count + " file(s) · " + formatBytes(info.loaded) + " / " + formatBytes(info.total) + " · " + formatBytes(Math.round(info.speed)) + "/s";
	}

	function initAdminDashboardUploader() {
		var dropzone = document.getElementById("admin-upload-dropzone");
		var input = document.getElementById("admin-upload-input");
		var statusEl = document.getElementById("admin-upload-status");
		var fillEl = document.getElementById("admin-upload-progress-fill");
		var metaEl = document.getElementById("admin-upload-progress-meta");
		var errEl = document.getElementById("admin-upload-error");
		if (!dropzone || !input) {
			return;
		}
		var busy = false;

		function handleFiles(fileList) {
			if (busy) {
				return;
			}
			var valid = [];
			for (var i = 0; i < fileList.length; i += 1) {
				if (isAllowedNovelFile(fileList[i].name)) {
					valid.push(fileList[i]);
				}
			}
			if (valid.length === 0) {
				errEl.textContent = "Please select a .zip archive or one or more .epub files.";
				errEl.hidden = false;
				return;
			}
			busy = true;
			errEl.hidden = true;
			dropzone.classList.add("is-busy");

			var createdId = "";
			createUploadSession(0).then(function (sess) {
				createdId = sess.id;
				return uploadFilesParallel(sess.id, valid, function (info) {
					renderProgress(statusEl, fillEl, metaEl, info);
				}).then(function () {
					window.location.href = sess.review_url;
				});
			}).catch(function (err) {
				if (createdId) {
					fetch("/admin/uploads/" + encodeURIComponent(createdId) + "/cancel", { method: "POST" }).catch(function () {});
				}
				busy = false;
				dropzone.classList.remove("is-busy");
				statusEl.hidden = true;
				errEl.textContent = err.message || "Upload failed.";
				errEl.hidden = false;
			});
		}

		bindDropzone(dropzone, input, handleFiles);
	}

	function initNovelEditor(mode, dataElId) {
		var dataEl = document.getElementById(dataElId);
		if (!dataEl) {
			return;
		}
		var initData = JSON.parse(dataEl.textContent);
		var isEditMode = mode === "edit";

		var state = {
			uploadId: isEditMode ? "" : initData.upload_id,
			seriesId: isEditMode ? initData.series_id : 0,
			seriesName: initData.series_name || "",
			isPrivate: !!initData.is_private,
			coverMode: initData.cover_mode || "latest",
			coverRef: initData.cover_ref || "",
			coverImagePath: "",
			epubCoverUrl: "",
			epubCoverName: "",
			coverAuthor: initData.cover_author || "",
			defaultAuthor: initData.default_author || "",
			customCoverUrl: initData.custom_cover_url || "",
			fallbackCover: initData.fallback_cover || "/static/cover-fallback.png",
			volumes: []
		};

		for (var i = 0; i < initData.volumes.length; i += 1) {
			var v = initData.volumes[i];
			if (isEditMode) {
				state.volumes.push({
					kind: v.kind || "existing",
					id: v.id || 0,
					stagedId: v.staged_id || "",
					filename: v.filename || "",
					displayName: v.display_name || "",
					author: v.author || "",
					coverUrl: v.cover_url || state.fallbackCover,
					hasCover: !!v.has_cover,
					coverMode: "",
					coverImagePath: "",
					coverFile: "",
					coverAuthor: ""
				});
			} else {
				state.volumes.push({
					kind: "staged",
					id: 0,
					stagedId: v.id,
					filename: v.filename || "",
					displayName: v.display_name || "",
					author: v.author || "",
					coverUrl: v.cover_url || state.fallbackCover,
					hasCover: !!v.has_cover,
					coverMode: "",
					coverImagePath: "",
					coverFile: "",
					coverAuthor: ""
				});
			}
		}

		var alertEl = document.getElementById("editor-alert");
		var titleInput = document.getElementById("editor-series-name");
		var visPublicBtn = document.getElementById("vis-public");
		var visPrivateBtn = document.getElementById("vis-private");
		var coverPreview = document.getElementById("editor-cover-preview");
		var coverLabel = document.getElementById("editor-cover-label");
		var coverNotice = document.getElementById("editor-cover-notice");
		var btnCoverLatest = document.getElementById("btn-cover-latest");
		var btnCoverEpub = document.getElementById("btn-cover-epub");
		var btnCoverUpload = document.getElementById("btn-cover-upload");
		var btnCoverTitle = document.getElementById("btn-cover-title");
		var coverInput = document.getElementById("editor-cover-input");
		var volumeCoverInput = document.getElementById("editor-volume-cover-input");
		var coverAuthorWrap = document.getElementById("editor-cover-author-wrap");
		var coverAuthorInput = document.getElementById("editor-cover-author");
		var dropzone = document.getElementById("editor-dropzone");
		var fileInput = document.getElementById("editor-file-input");
		var statusEl = document.getElementById("editor-upload-status");
		var fillEl = document.getElementById("editor-upload-progress-fill");
		var metaEl = document.getElementById("editor-upload-progress-meta");
		var volCountEl = document.getElementById("editor-volume-count");
		var volListEl = document.getElementById("editor-volumes-list");
		var btnNaturalSort = document.getElementById("btn-natural-sort");
		var btnReverseOrder = document.getElementById("btn-reverse-order");

		var pickerModal = document.getElementById("cover-picker-modal");
		var pickerTitle = document.getElementById("cover-picker-title");
		var btnClosePicker = document.getElementById("btn-close-cover-picker");
		var pickerVolumeSelect = document.getElementById("cover-picker-volume");
		var pickerExtraActions = document.getElementById("cover-picker-extra-actions");
		var btnPickerUpload = document.getElementById("btn-picker-upload");
		var btnPickerTitle = document.getElementById("btn-picker-title");
		var pickerStatus = document.getElementById("cover-picker-status");
		var pickerGrid = document.getElementById("cover-picker-grid");

		var dragIndex = -1;
		var uploading = false;
		var previewTimer = null;
		var volPreviewTimers = {};
		var epubImagesCache = {};
		var pickerTarget = null;
		var pendingVolumeCoverIndex = -1;

		if (coverAuthorInput) {
			coverAuthorInput.value = state.coverAuthor;
		}

		function showError(msg, dupSeriesId) {
			alertEl.innerHTML = "";
			var span = document.createElement("span");
			span.textContent = msg;
			alertEl.appendChild(span);
			if (dupSeriesId && dupSeriesId > 0) {
				var sep = document.createTextNode(" ");
				alertEl.appendChild(sep);
				var link = document.createElement("a");
				link.href = "/admin/series/" + dupSeriesId + "/edit";
				link.textContent = "Edit existing series";
				link.className = "alert-link";
				alertEl.appendChild(link);
			}
			alertEl.hidden = false;
		}

		function clearError() {
			alertEl.hidden = true;
			alertEl.innerHTML = "";
		}

		function volumeCoverRef(vol) {
			if (!isEditMode) {
				return vol.stagedId;
			}
			if (vol.kind === "existing") {
				return "vol:" + vol.id;
			}
			return "staged:" + vol.stagedId;
		}

		function volumeCacheKey(vol) {
			if (vol.kind === "existing") {
				return "existing:" + vol.id;
			}
			return "staged:" + state.uploadId + ":" + vol.stagedId;
		}

		function resolveDefaultAuthor() {
			for (var i = state.volumes.length - 1; i >= 0; i -= 1) {
				var a = (state.volumes[i].author || "").trim();
				if (a) {
					return a;
				}
			}
			return (state.defaultAuthor || "").trim();
		}

		function resolveSeriesCoverAuthor() {
			var custom = (state.coverAuthor || "").trim();
			if (custom) {
				return custom;
			}
			return resolveDefaultAuthor();
		}

		function titleAuthorPreviewUrl(title, author) {
			return "/admin/cover-preview?title=" + encodeURIComponent(title || "Untitled Novel") + "&author=" + encodeURIComponent(author || "");
		}

		function hasAnyVolumeCover() {
			for (var i = 0; i < state.volumes.length; i += 1) {
				if (state.volumes[i].hasCover) {
					return true;
				}
			}
			return false;
		}

		function updateVisibilityUI() {
			if (state.isPrivate) {
				visPrivateBtn.className = "visibility-btn active private";
				visPrivateBtn.innerHTML = "&#10003; Private";
				visPublicBtn.className = "visibility-btn";
				visPublicBtn.textContent = "Public";
			} else {
				visPublicBtn.className = "visibility-btn active public";
				visPublicBtn.innerHTML = "&#10003; Public";
				visPrivateBtn.className = "visibility-btn";
				visPrivateBtn.textContent = "Private";
			}
		}

		function setCoverButtonActive(btn, active) {
			if (!btn) {
				return;
			}
			if (active) {
				btn.classList.add("btn-cover-active");
			} else {
				btn.classList.remove("btn-cover-active");
			}
		}

		function updateCoverPreview() {
			var src = state.fallbackCover;
			var label = "Cover: Latest volume";
			if (state.coverMode === "custom" && state.customCoverUrl) {
				src = state.customCoverUrl;
				label = "Cover: Custom image";
			} else if (state.coverMode === "epub_image") {
				src = state.epubCoverUrl || state.customCoverUrl || state.fallbackCover;
				label = state.epubCoverName ? ("Cover: " + state.epubCoverName) : "Cover: EPUB image";
			} else if (state.coverMode === "title_author") {
				var curTitle = titleInput.value.trim() || state.seriesName || "Untitled Novel";
				var curAuthor = resolveSeriesCoverAuthor();
				src = titleAuthorPreviewUrl(curTitle, curAuthor);
				label = "Cover: Title & Author";
			} else if (state.coverMode === "volume" && state.coverRef) {
				var found = null;
				for (var i = 0; i < state.volumes.length; i += 1) {
					if (volumeCoverRef(state.volumes[i]) === state.coverRef) {
						found = state.volumes[i];
						break;
					}
				}
				if (found) {
					src = found.coverUrl || state.fallbackCover;
					label = "Cover: " + (found.displayName || found.filename);
				} else {
					state.coverMode = "latest";
					state.coverRef = "";
				}
			}
			if (state.coverMode === "latest") {
				for (var j = state.volumes.length - 1; j >= 0; j -= 1) {
					if (state.volumes[j].hasCover && state.volumes[j].coverUrl && state.volumes[j].coverUrl !== state.fallbackCover) {
						src = state.volumes[j].coverUrl;
						break;
					}
				}
			}

			coverPreview.src = src;
			coverLabel.textContent = label;

			if (coverNotice) {
				var missingCover = state.coverMode === "latest" && !hasAnyVolumeCover() && state.volumes.length > 0;
				coverNotice.hidden = !missingCover;
			}
			if (coverAuthorWrap) {
				coverAuthorWrap.hidden = state.coverMode !== "title_author";
				if (state.coverMode === "title_author" && coverAuthorInput && !coverAuthorInput.value) {
					coverAuthorInput.placeholder = resolveDefaultAuthor() || "Author name (optional)";
				}
			}
			if (btnCoverEpub) {
				btnCoverEpub.disabled = state.volumes.length === 0;
			}

			setCoverButtonActive(btnCoverLatest, state.coverMode === "latest");
			setCoverButtonActive(btnCoverEpub, state.coverMode === "epub_image");
			setCoverButtonActive(btnCoverUpload, state.coverMode === "custom");
			setCoverButtonActive(btnCoverTitle, state.coverMode === "title_author");
		}

		function scheduleSeriesPreviewUpdate() {
			if (state.coverMode !== "title_author") {
				return;
			}
			if (previewTimer) {
				window.clearTimeout(previewTimer);
			}
			previewTimer = window.setTimeout(function () {
				previewTimer = null;
				updateCoverPreview();
			}, 160);
		}

		function closeCoverPicker() {
			if (!pickerModal) {
				return;
			}
			pickerModal.hidden = true;
			pickerTarget = null;
		}

		function fetchVolumeImages(vol) {
			var key = volumeCacheKey(vol);
			if (epubImagesCache[key]) {
				return Promise.resolve(epubImagesCache[key]);
			}
			var url = "";
			if (vol.kind === "existing") {
				url = "/admin/volumes/" + encodeURIComponent(String(vol.id)) + "/images";
			} else {
				url = "/admin/uploads/" + encodeURIComponent(state.uploadId) + "/volumes/" + encodeURIComponent(vol.stagedId) + "/images";
			}
			return fetch(url).then(function (res) {
				return res.json().catch(function () {
					return { ok: false, error: "Failed to load EPUB images." };
				});
			}).then(function (data) {
				if (!data.ok) {
					throw new Error(data.error || "Failed to load EPUB images.");
				}
				var imgs = data.images || [];
				epubImagesCache[key] = imgs;
				return imgs;
			});
		}

		function renderPickerImagesForVolume(volIdx) {
			if (!pickerGrid || !pickerStatus) {
				return;
			}
			var vol = state.volumes[volIdx];
			if (!vol) {
				pickerGrid.innerHTML = "";
				pickerStatus.textContent = "No volumes available.";
				pickerStatus.hidden = false;
				return;
			}
			pickerGrid.innerHTML = "";
			pickerStatus.textContent = "Loading images from EPUB...";
			pickerStatus.hidden = false;

			var activeTarget = pickerTarget;
			fetchVolumeImages(vol).then(function (images) {
				if (pickerModal.hidden || pickerTarget !== activeTarget) {
					return;
				}
				if (images.length === 0) {
					pickerStatus.textContent = "No images found in this EPUB.";
					pickerStatus.hidden = false;
					return;
				}
				pickerStatus.hidden = true;
				pickerGrid.innerHTML = "";

				var currentSelectedPath = "";
				if (activeTarget.kind === "series" && state.coverMode === "epub_image" && state.coverRef === volumeCoverRef(vol)) {
					currentSelectedPath = state.coverImagePath;
				} else if (activeTarget.kind === "volume" && vol.coverMode === "epub_image") {
					currentSelectedPath = vol.coverImagePath;
				}

				for (var i = 0; i < images.length; i += 1) {
					(function (img) {
						var btn = document.createElement("button");
						btn.type = "button";
						btn.className = "cover-picker-item" + (currentSelectedPath === img.path ? " selected" : "");

						var thumb = document.createElement("img");
						thumb.src = img.url;
						thumb.alt = img.name;
						thumb.loading = "lazy";
						btn.appendChild(thumb);

						var caption = document.createElement("span");
						caption.className = "cover-picker-name";
						caption.textContent = img.name;
						caption.title = img.path;
						btn.appendChild(caption);

						btn.addEventListener("click", function () {
							if (activeTarget.kind === "series") {
								state.coverMode = "epub_image";
								state.coverRef = volumeCoverRef(vol);
								state.coverImagePath = img.path;
								state.epubCoverUrl = img.url;
								state.epubCoverName = img.name;
							} else {
								vol.coverMode = "epub_image";
								vol.coverImagePath = img.path;
								vol.coverFile = "";
								vol.coverUrl = img.url;
								vol.hasCover = true;
							}
							closeCoverPicker();
							renderVolumes();
						});

						pickerGrid.appendChild(btn);
					})(images[i]);
				}
			}).catch(function (err) {
				if (pickerModal.hidden || pickerTarget !== activeTarget) {
					return;
				}
				pickerStatus.textContent = err.message || "Failed to load EPUB images.";
				pickerStatus.hidden = false;
			});
		}

		function openCoverPicker(target) {
			if (!pickerModal || state.volumes.length === 0) {
				return;
			}
			pickerTarget = target;
			pickerModal.hidden = false;

			if (target.kind === "series") {
				pickerTitle.textContent = "Choose Cover from EPUB";
				if (pickerExtraActions) {
					pickerExtraActions.hidden = true;
				}
				var selectedIdx = state.volumes.length - 1;
				if (state.coverRef) {
					for (var i = 0; i < state.volumes.length; i += 1) {
						if (volumeCoverRef(state.volumes[i]) === state.coverRef) {
							selectedIdx = i;
							break;
						}
					}
				}
				if (pickerVolumeSelect) {
					pickerVolumeSelect.innerHTML = "";
					for (var j = 0; j < state.volumes.length; j += 1) {
						var opt = document.createElement("option");
						opt.value = String(j);
						opt.textContent = state.volumes[j].displayName || state.volumes[j].filename;
						if (j === selectedIdx) {
							opt.selected = true;
						}
						pickerVolumeSelect.appendChild(opt);
					}
					pickerVolumeSelect.hidden = state.volumes.length <= 1;
				}
				renderPickerImagesForVolume(selectedIdx);
			} else {
				var vol = state.volumes[target.index];
				pickerTitle.textContent = "Volume Cover: " + (vol.displayName || vol.filename);
				if (pickerVolumeSelect) {
					pickerVolumeSelect.hidden = true;
				}
				if (pickerExtraActions) {
					pickerExtraActions.hidden = false;
				}
				renderPickerImagesForVolume(target.index);
			}
		}

		function moveVolume(fromIdx, toIdx) {
			if (fromIdx < 0 || toIdx < 0 || fromIdx >= state.volumes.length || toIdx >= state.volumes.length || fromIdx === toIdx) {
				return;
			}
			var item = state.volumes.splice(fromIdx, 1)[0];
			state.volumes.splice(toIdx, 0, item);
			renderVolumes();
		}

		function removeVolume(idx) {
			var vol = state.volumes[idx];
			if (!vol) {
				return;
			}
			var removedRef = volumeCoverRef(vol);
			if ((state.coverMode === "volume" || state.coverMode === "epub_image") && state.coverRef === removedRef) {
				state.coverMode = "latest";
				state.coverRef = "";
				state.coverImagePath = "";
				state.epubCoverUrl = "";
				state.epubCoverName = "";
			}
			state.volumes.splice(idx, 1);
			if (!isEditMode && state.uploadId && vol.stagedId) {
				fetch("/admin/uploads/" + encodeURIComponent(state.uploadId) + "/volumes/" + encodeURIComponent(vol.stagedId) + "/delete", { method: "POST" }).catch(function () {});
			}
			renderVolumes();
		}

		function renderVolumes() {
			volCountEl.textContent = String(state.volumes.length);
			volListEl.innerHTML = "";
			if (state.volumes.length === 0) {
				var empty = document.createElement("p");
				empty.className = "empty-state";
				empty.textContent = "No volumes yet. Drop .epub or .zip files above.";
				volListEl.appendChild(empty);
				updateCoverPreview();
				return;
			}

			for (var i = 0; i < state.volumes.length; i += 1) {
				(function (idx) {
					var vol = state.volumes[idx];
					var row = document.createElement("div");
					row.className = "editor-volume-row";
					row.draggable = true;

					row.addEventListener("dragstart", function (ev) {
						dragIndex = idx;
						row.classList.add("dragging");
						if (ev.dataTransfer) {
							ev.dataTransfer.effectAllowed = "move";
							ev.dataTransfer.setData("text/plain", String(idx));
						}
					});
					row.addEventListener("dragend", function () {
						dragIndex = -1;
						row.classList.remove("dragging");
					});
					row.addEventListener("dragover", function (ev) {
						ev.preventDefault();
						row.classList.add("drag-target");
					});
					row.addEventListener("dragleave", function () {
						row.classList.remove("drag-target");
					});
					row.addEventListener("drop", function (ev) {
						ev.preventDefault();
						row.classList.remove("drag-target");
						if (dragIndex >= 0 && dragIndex !== idx) {
							moveVolume(dragIndex, idx);
						}
					});

					var handle = document.createElement("span");
					handle.className = "editor-drag-handle";
					handle.title = "Drag to reorder";
					handle.textContent = String(idx + 1);
					row.appendChild(handle);

					var thumb = document.createElement("img");
					thumb.className = "editor-volume-thumb editor-volume-thumb-clickable";
					thumb.src = vol.coverUrl || state.fallbackCover;
					thumb.alt = vol.displayName || vol.filename;
					thumb.title = "Click to choose volume cover";
					thumb.addEventListener("click", function () {
						openCoverPicker({ kind: "volume", index: idx });
					});
					row.appendChild(thumb);

					var info = document.createElement("div");
					info.className = "editor-volume-info";

					var nameRow = document.createElement("div");
					nameRow.className = "editor-volume-name-row";

					var nameInput = document.createElement("input");
					nameInput.type = "text";
					nameInput.className = "editor-volume-input";
					nameInput.value = vol.displayName;
					nameInput.placeholder = "Volume title";
					nameInput.addEventListener("input", function () {
						vol.displayName = nameInput.value;
						if (vol.coverMode === "title_author") {
							var vKey = volumeCoverRef(vol);
							if (volPreviewTimers[vKey]) {
								window.clearTimeout(volPreviewTimers[vKey]);
							}
							volPreviewTimers[vKey] = window.setTimeout(function () {
								delete volPreviewTimers[vKey];
								var tUrl = titleAuthorPreviewUrl(vol.displayName.trim() || vol.filename, vol.coverAuthor || vol.author || resolveDefaultAuthor());
								vol.coverUrl = tUrl;
								thumb.src = tUrl;
								updateCoverPreview();
							}, 180);
						} else if (state.coverMode === "volume" && state.coverRef === volumeCoverRef(vol)) {
							updateCoverPreview();
						}
					});
					nameRow.appendChild(nameInput);

					if (isEditMode && vol.kind === "staged") {
						var badge = document.createElement("span");
						badge.className = "volume-new-badge";
						badge.textContent = "New";
						nameRow.appendChild(badge);
					}
					if (!vol.hasCover) {
						var noCovBadge = document.createElement("span");
						noCovBadge.className = "volume-nocover-badge";
						noCovBadge.textContent = "No cover";
						nameRow.appendChild(noCovBadge);
					}
					info.appendChild(nameRow);

					var sub = document.createElement("span");
					sub.className = "editor-volume-sub";
					sub.textContent = vol.author ? (vol.filename + " · " + vol.author) : vol.filename;
					info.appendChild(sub);
					row.appendChild(info);

					var actions = document.createElement("div");
					actions.className = "editor-volume-actions";

					var pickBtn = document.createElement("button");
					pickBtn.type = "button";
					pickBtn.className = "btn btn-sm" + (vol.hasCover ? "" : " btn-cover-missing");
					pickBtn.textContent = vol.hasCover ? "Edit Cover" : "Set Cover";
					pickBtn.title = "Choose cover from EPUB images, upload custom cover, or use Title & Author";
					pickBtn.addEventListener("click", function () {
						openCoverPicker({ kind: "volume", index: idx });
					});
					actions.appendChild(pickBtn);

					var ref = volumeCoverRef(vol);
					var isSelectedCover = state.coverMode === "volume" && state.coverRef === ref;
					var covBtn = document.createElement("button");
					covBtn.type = "button";
					covBtn.className = "btn btn-sm" + (isSelectedCover ? " btn-cover-active" : "");
					covBtn.textContent = isSelectedCover ? "Series ✓" : "Series";
					covBtn.title = "Use this volume's cover for the novel";
					covBtn.addEventListener("click", function () {
						state.coverMode = "volume";
						state.coverRef = ref;
						state.coverImagePath = "";
						renderVolumes();
					});
					actions.appendChild(covBtn);

					var upBtn = document.createElement("button");
					upBtn.type = "button";
					upBtn.className = "btn btn-sm btn-icon";
					upBtn.textContent = "↑";
					upBtn.title = "Move up";
					upBtn.disabled = idx === 0;
					upBtn.addEventListener("click", function () {
						moveVolume(idx, idx - 1);
					});
					actions.appendChild(upBtn);

					var downBtn = document.createElement("button");
					downBtn.type = "button";
					downBtn.className = "btn btn-sm btn-icon";
					downBtn.textContent = "↓";
					downBtn.title = "Move down";
					downBtn.disabled = idx === state.volumes.length - 1;
					downBtn.addEventListener("click", function () {
						moveVolume(idx, idx + 1);
					});
					actions.appendChild(downBtn);

					var rmBtn = document.createElement("button");
					rmBtn.type = "button";
					rmBtn.className = "btn btn-danger btn-sm btn-icon";
					rmBtn.textContent = "✕";
					rmBtn.title = "Remove volume";
					rmBtn.addEventListener("click", function () {
						removeVolume(idx);
					});
					actions.appendChild(rmBtn);

					row.appendChild(actions);
					volListEl.appendChild(row);
				})(i);
			}

			updateCoverPreview();
		}

		function ensureStagingSession() {
			if (state.uploadId) {
				return Promise.resolve(state.uploadId);
			}
			return createUploadSession(state.seriesId).then(function (sess) {
				state.uploadId = sess.id;
				return sess.id;
			});
		}

		function handleAddFiles(fileList) {
			if (uploading) {
				return;
			}
			var valid = [];
			for (var i = 0; i < fileList.length; i += 1) {
				if (isAllowedNovelFile(fileList[i].name)) {
					valid.push(fileList[i]);
				}
			}
			if (valid.length === 0) {
				showError("Please select .epub or .zip files.");
				return;
			}
			uploading = true;
			clearError();
			dropzone.classList.add("is-busy");

			ensureStagingSession().then(function (uid) {
				return uploadFilesParallel(uid, valid, function (info) {
					renderProgress(statusEl, fillEl, metaEl, info);
				});
			}).then(function (responses) {
				for (var r = 0; r < responses.length; r += 1) {
					var resp = responses[r];
					if (!resp) {
						continue;
					}
					if (!isEditMode && !titleInput.value.trim() && resp.series_name) {
						titleInput.value = resp.series_name;
						state.seriesName = resp.series_name;
					}
					if (resp.volumes) {
						for (var k = 0; k < resp.volumes.length; k += 1) {
							var nv = resp.volumes[k];
							state.volumes.push({
								kind: "staged",
								id: 0,
								stagedId: nv.id,
								filename: nv.filename,
								displayName: nv.display_name,
								author: nv.author || "",
								coverUrl: nv.cover_url || state.fallbackCover,
								hasCover: !!nv.has_cover,
								coverMode: "",
								coverImagePath: "",
								coverFile: "",
								coverAuthor: ""
							});
						}
					}
				}
				uploading = false;
				dropzone.classList.remove("is-busy");
				statusEl.hidden = true;
				renderVolumes();
			}).catch(function (err) {
				uploading = false;
				dropzone.classList.remove("is-busy");
				statusEl.hidden = true;
				showError(err.message || "Failed to upload files.");
			});
		}

		titleInput.addEventListener("input", function () {
			state.seriesName = titleInput.value;
			scheduleSeriesPreviewUpdate();
		});
		if (coverAuthorInput) {
			coverAuthorInput.addEventListener("input", function () {
				state.coverAuthor = coverAuthorInput.value;
				scheduleSeriesPreviewUpdate();
			});
		}

		visPublicBtn.addEventListener("click", function () {
			state.isPrivate = false;
			updateVisibilityUI();
		});
		visPrivateBtn.addEventListener("click", function () {
			state.isPrivate = true;
			updateVisibilityUI();
		});
		btnCoverLatest.addEventListener("click", function () {
			state.coverMode = "latest";
			state.coverRef = "";
			state.coverImagePath = "";
			renderVolumes();
		});
		if (btnCoverEpub) {
			btnCoverEpub.addEventListener("click", function () {
				openCoverPicker({ kind: "series" });
			});
		}
		if (btnCoverTitle) {
			btnCoverTitle.addEventListener("click", function () {
				state.coverMode = "title_author";
				state.coverRef = "";
				state.coverImagePath = "";
				if (coverAuthorInput && !coverAuthorInput.value) {
					coverAuthorInput.value = resolveDefaultAuthor();
					state.coverAuthor = coverAuthorInput.value;
				}
				renderVolumes();
			});
		}
		btnCoverUpload.addEventListener("click", function () {
			coverInput.value = "";
			coverInput.click();
		});
		coverInput.addEventListener("change", function () {
			if (!coverInput.files || coverInput.files.length === 0) {
				return;
			}
			var imgFile = coverInput.files[0];
			clearError();
			ensureStagingSession().then(function (uid) {
				var url = "/admin/uploads/" + encodeURIComponent(uid) + "/cover?name=" + encodeURIComponent(imgFile.name);
				return xhrUploadFile(url, imgFile, null);
			}).then(function (resp) {
				state.coverMode = "custom";
				state.coverRef = "";
				state.coverImagePath = "";
				state.customCoverUrl = resp.cover_url;
				renderVolumes();
			}).catch(function (err) {
				showError(err.message || "Failed to upload cover image.");
			});
		});

		if (volumeCoverInput) {
			volumeCoverInput.addEventListener("change", function () {
				if (!volumeCoverInput.files || volumeCoverInput.files.length === 0 || pendingVolumeCoverIndex < 0) {
					return;
				}
				var targetIdx = pendingVolumeCoverIndex;
				pendingVolumeCoverIndex = -1;
				var vol = state.volumes[targetIdx];
				if (!vol) {
					return;
				}
				var imgFile = volumeCoverInput.files[0];
				clearError();
				ensureStagingSession().then(function (uid) {
					var url = "/admin/uploads/" + encodeURIComponent(uid) + "/cover?target=volume&name=" + encodeURIComponent(imgFile.name);
					return xhrUploadFile(url, imgFile, null);
				}).then(function (resp) {
					vol.coverMode = "custom";
					vol.coverImagePath = "";
					vol.coverFile = resp.cover_file;
					vol.coverUrl = resp.cover_url;
					vol.hasCover = true;
					closeCoverPicker();
					renderVolumes();
				}).catch(function (err) {
					showError(err.message || "Failed to upload volume cover image.");
				});
			});
		}

		if (btnClosePicker) {
			btnClosePicker.addEventListener("click", closeCoverPicker);
		}
		if (pickerModal) {
			pickerModal.addEventListener("click", function (ev) {
				if (ev.target === pickerModal) {
					closeCoverPicker();
				}
			});
			document.addEventListener("keydown", function (ev) {
				if (ev.key === "Escape" && !pickerModal.hidden) {
					closeCoverPicker();
				}
			});
		}
		if (pickerVolumeSelect) {
			pickerVolumeSelect.addEventListener("change", function () {
				var idx = parseInt(pickerVolumeSelect.value, 10);
				if (!isNaN(idx)) {
					renderPickerImagesForVolume(idx);
				}
			});
		}
		if (btnPickerUpload) {
			btnPickerUpload.addEventListener("click", function () {
				if (!pickerTarget || pickerTarget.kind !== "volume") {
					return;
				}
				pendingVolumeCoverIndex = pickerTarget.index;
				volumeCoverInput.value = "";
				volumeCoverInput.click();
			});
		}
		if (btnPickerTitle) {
			btnPickerTitle.addEventListener("click", function () {
				if (!pickerTarget || pickerTarget.kind !== "volume") {
					return;
				}
				var vol = state.volumes[pickerTarget.index];
				if (!vol) {
					return;
				}
				vol.coverMode = "title_author";
				vol.coverImagePath = "";
				vol.coverFile = "";
				vol.coverAuthor = vol.author || resolveDefaultAuthor();
				vol.coverUrl = titleAuthorPreviewUrl(vol.displayName.trim() || vol.filename, vol.coverAuthor);
				vol.hasCover = true;
				closeCoverPicker();
				renderVolumes();
			});
		}

		btnNaturalSort.addEventListener("click", function () {
			state.volumes.sort(function (a, b) {
				return naturalCompare(a.displayName || a.filename, b.displayName || b.filename);
			});
			renderVolumes();
		});
		btnReverseOrder.addEventListener("click", function () {
			state.volumes.reverse();
			renderVolumes();
		});

		bindDropzone(dropzone, fileInput, handleAddFiles);

		if (!isEditMode) {
			var btnPublish = document.getElementById("btn-publish-upload");
			var btnCancel = document.getElementById("btn-cancel-upload");

			if (initData.duplicate_id && initData.duplicate_id > 0) {
				showError("A novel with this title already exists. Rename it or add volumes on the existing series Edit page.", initData.duplicate_id);
			}

			btnPublish.addEventListener("click", function () {
				clearError();
				var name = titleInput.value.trim();
				if (!name) {
					showError("Novel title cannot be empty.");
					titleInput.focus();
					return;
				}
				if (state.volumes.length === 0) {
					showError("Add at least one volume before publishing.");
					return;
				}
				btnPublish.disabled = true;
				btnPublish.textContent = "Publishing...";
				var volsPayload = [];
				for (var i = 0; i < state.volumes.length; i += 1) {
					var v = state.volumes[i];
					volsPayload.push({
						id: v.stagedId,
						display_name: v.displayName.trim() || v.filename,
						cover_mode: v.coverMode || "",
						cover_image_path: v.coverImagePath || "",
						cover_file: v.coverFile || "",
						cover_author: v.coverAuthor || ""
					});
				}
				postJson("/admin/uploads/" + encodeURIComponent(state.uploadId) + "/publish", {
					series_name: name,
					is_private: state.isPrivate,
					cover_mode: state.coverMode,
					cover_ref: state.coverRef,
					cover_image_path: state.coverImagePath || "",
					cover_author: state.coverAuthor || "",
					volumes: volsPayload
				}).then(function (resp) {
					if (!resp.ok) {
						btnPublish.disabled = false;
						btnPublish.textContent = "Publish Novel";
						showError(resp.error || "Publish failed.", resp.duplicate_series_id || 0);
						return;
					}
					window.location.href = resp.redirect || "/admin";
				}).catch(function () {
					btnPublish.disabled = false;
					btnPublish.textContent = "Publish Novel";
					showError("Network error while publishing.");
				});
			});

			btnCancel.addEventListener("click", function () {
				if (!window.confirm("Discard this upload and delete all staged files?")) {
					return;
				}
				btnCancel.disabled = true;
				fetch("/admin/uploads/" + encodeURIComponent(state.uploadId) + "/cancel", { method: "POST" }).then(function () {
					window.location.href = "/admin";
				}).catch(function () {
					window.location.href = "/admin";
				});
			});
		} else {
			var btnSave = document.getElementById("btn-save-series");
			var btnCancelEdit = document.getElementById("btn-cancel-edit");
			var btnDeleteSeries = document.getElementById("btn-delete-series");

			btnSave.addEventListener("click", function () {
				clearError();
				var name = titleInput.value.trim();
				if (!name) {
					showError("Novel title cannot be empty.");
					titleInput.focus();
					return;
				}
				if (state.volumes.length === 0) {
					showError("A series must have at least one volume. Use Delete Series to remove the entire novel.");
					return;
				}
				btnSave.disabled = true;
				btnSave.textContent = "Saving...";
				var volsPayload = [];
				for (var i = 0; i < state.volumes.length; i += 1) {
					var v = state.volumes[i];
					volsPayload.push({
						kind: v.kind,
						id: v.id || 0,
						staged_id: v.stagedId || "",
						display_name: v.displayName.trim() || v.filename,
						cover_mode: v.coverMode || "",
						cover_image_path: v.coverImagePath || "",
						cover_file: v.coverFile || "",
						cover_author: v.coverAuthor || ""
					});
				}
				postJson("/admin/series/" + state.seriesId + "/edit", {
					series_name: name,
					is_private: state.isPrivate,
					cover_mode: state.coverMode,
					cover_ref: state.coverRef,
					cover_image_path: state.coverImagePath || "",
					cover_author: state.coverAuthor || "",
					upload_id: state.uploadId || "",
					volumes: volsPayload
				}).then(function (resp) {
					if (!resp.ok) {
						btnSave.disabled = false;
						btnSave.textContent = "Save Changes";
						showError(resp.error || "Failed to save changes.");
						return;
					}
					window.location.href = resp.redirect || ("/series/" + state.seriesId);
				}).catch(function () {
					btnSave.disabled = false;
					btnSave.textContent = "Save Changes";
					showError("Network error while saving.");
				});
			});

			btnCancelEdit.addEventListener("click", function () {
				var target = "/series/" + state.seriesId;
				if (state.uploadId) {
					fetch("/admin/uploads/" + encodeURIComponent(state.uploadId) + "/cancel", { method: "POST" }).finally(function () {
						window.location.href = target;
					});
				} else {
					window.location.href = target;
				}
			});

			btnDeleteSeries.addEventListener("click", function () {
				var confirmMsg = "Delete \"" + state.seriesName + "\" and permanently remove all its EPUB files from disk?";
				if (!window.confirm(confirmMsg)) {
					return;
				}
				btnDeleteSeries.disabled = true;
				btnDeleteSeries.textContent = "Deleting...";
				var cleanup = state.uploadId
					? fetch("/admin/uploads/" + encodeURIComponent(state.uploadId) + "/cancel", { method: "POST" }).catch(function () {})
					: Promise.resolve();
				cleanup.then(function () {
					return fetch("/admin/series/" + state.seriesId + "/delete", { method: "POST" });
				}).then(function (res) {
					return res.json();
				}).then(function (resp) {
					if (!resp.ok) {
						btnDeleteSeries.disabled = false;
						btnDeleteSeries.textContent = "Delete Series";
						showError(resp.error || "Failed to delete series.");
						return;
					}
					window.location.href = resp.redirect || "/admin";
				}).catch(function () {
					btnDeleteSeries.disabled = false;
					btnDeleteSeries.textContent = "Delete Series";
					showError("Network error while deleting series.");
				});
			});
		}

		updateVisibilityUI();
		renderVolumes();
	}

	initAdminDashboardUploader();
	initNovelEditor("review", "upload-review-data");
	initNovelEditor("edit", "series-edit-data");
})();
