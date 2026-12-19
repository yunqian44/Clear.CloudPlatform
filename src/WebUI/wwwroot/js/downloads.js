(() => {
    function bindCatalog(query = "", selectedPlatform = "") {
        const catalog = document.querySelector(".catalog");
        const search = document.querySelector(".search input");
        if (!search) return;
        // Keep a search across updates even if the list briefly becomes empty.
        search.value = query;
        if (!catalog) return;

        const entries = catalog.querySelectorAll("[data-name]");
        const platforms = document.querySelectorAll(".platforms button");
        const toolbar = document.querySelector(".toolbar");
        const empty = document.getElementById("no-results");
        const count = document.querySelector(".release-count");
        const notice = document.querySelector(".notice");
        let noticeTimer;

        function filterEntries() {
            const query = search.value.trim().toLowerCase();
            let visible = 0;
            for (const entry of entries) {
                const matchesPlatform = !selectedPlatform || entry.dataset.platform === selectedPlatform;
                entry.hidden = !matchesPlatform || !entry.dataset.name.toLowerCase().includes(query);
                if (!entry.hidden) visible++;
            }
            if (count) count.textContent = `共 ${visible} 个下载项`;
            catalog.hidden = visible === 0;
            empty.hidden = visible !== 0;
        }

        function selectPlatform(platform) {
            selectedPlatform = platform;
            for (const button of platforms) {
                button.setAttribute("aria-pressed", String(button.dataset.platform === platform));
            }
            filterEntries();
        }

        search.addEventListener("input", filterEntries);
        for (const button of platforms) {
            button.addEventListener("click", () => selectPlatform(button.dataset.platform));
        }
        document.getElementById("clear-filters").addEventListener("click", () => {
            search.value = "";
            selectPlatform("");
            search.focus();
        });
        document.querySelector(".search").hidden = false;
        if (toolbar) toolbar.hidden = false;
        selectPlatform([...platforms].some(button => button.dataset.platform === selectedPlatform) ? selectedPlatform : "");

        for (const button of catalog.querySelectorAll(".copy")) {
            button.hidden = false;
            button.addEventListener("click", async () => {
                const value = button.dataset.hash || new URL(button.dataset.url, document.baseURI).href;
                try {
                    await navigator.clipboard.writeText(value);
                    notice.textContent = button.dataset.hash ? "已复制 SHA-256" : "已复制下载链接";
                    clearTimeout(noticeTimer);
                    noticeTimer = setTimeout(() => { notice.textContent = ""; }, 2200);
                } catch {
                    window.prompt("请手动复制以下内容", value);
                }
            });
        }
    }

    // A visible page checks the origin every 30 seconds. Only changed catalogs replace the list.
    let checking = false;
    async function checkForUpdates() {
        if (checking || document.hidden) return;
        const current = document.querySelector("main[data-catalog-revision]");
        if (!current) return;
        checking = true;
        const warning = current.querySelector(".sync-status");
        const abort = new AbortController();
        const timeout = setTimeout(() => abort.abort(), 15000);
        try {
            const response = await fetch(location.href, {
                headers: { "If-None-Match": 'W/"' + current.dataset.catalogRevision + '"' },
                cache: "no-store",
                redirect: "error",
                signal: abort.signal
            });
            if (response.status === 304) {
                warning.hidden = true;
                return;
            }
            // A failed table read renders the same navigation with an unavailable state.
            // Replace stale download links with that state and keep polling for recovery.
            if (!response.ok && response.status !== 503) throw new Error("Catalog unavailable");
            const page = new DOMParser().parseFromString(await response.text(), "text/html");
            const next = page.querySelector("main[data-catalog-revision]");
            if (!next) throw new Error("Missing catalog");
            warning.hidden = true;
            if (next.dataset.catalogRevision === current.dataset.catalogRevision) return;

            const search = current.querySelector(".search input");
            const focused = search && document.activeElement === search;
            const platform = current.querySelector('.platforms [aria-pressed="true"]')?.dataset.platform;
            const open = new Set([...current.querySelectorAll(".history[open]")]
                .map(history => history.closest(".tool"))
                .map(tool => tool.dataset.name + "/" + tool.dataset.platform));
            current.replaceWith(next);
            bindCatalog(search?.value, platform);
            for (const history of next.querySelectorAll(".history")) {
                const tool = history.closest(".tool");
                history.open = open.has(tool.dataset.name + "/" + tool.dataset.platform);
            }
            if (focused) {
                const input = next.querySelector(".search input");
                input?.focus({ preventScroll: true });
                input?.setSelectionRange(search.selectionStart, search.selectionEnd);
            }
        } catch {
            warning.hidden = false;
        } finally {
            clearTimeout(timeout);
            checking = false;
        }
    }

    bindCatalog();
    setInterval(checkForUpdates, 30000);
    document.addEventListener("visibilitychange", checkForUpdates);
})();
