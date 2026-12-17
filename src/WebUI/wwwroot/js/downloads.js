(() => {
    const catalog = document.querySelector(".catalog");
    if (!catalog) return;

    const tools = [...catalog.querySelectorAll(".tool")];
    const search = document.querySelector(".search input");
    const platforms = document.querySelectorAll(".platforms button");
    const empty = document.getElementById("no-results");
    const count = document.querySelector(".release-count");
    const notice = document.querySelector(".notice");
    let selectedPlatform = "";
    let noticeTimer;

    function filterTools() {
        const query = search.value.trim().toLowerCase();
        let visible = 0;
        for (const tool of tools) {
            const matchesPlatform = !selectedPlatform || tool.dataset.platform === selectedPlatform;
            tool.hidden = !matchesPlatform || !tool.dataset.name.toLowerCase().includes(query);
            if (!tool.hidden) visible++;
        }
        count.textContent = `共 ${visible} 个下载项`;
        catalog.hidden = visible === 0;
        empty.hidden = visible !== 0;
    }

    function selectPlatform(platform) {
        selectedPlatform = platform;
        for (const button of platforms) {
            button.setAttribute("aria-pressed", String(button.dataset.platform === platform));
        }
        filterTools();
    }

    search.addEventListener("input", filterTools);
    for (const button of platforms) {
        button.addEventListener("click", () => selectPlatform(button.dataset.platform));
    }
    document.getElementById("clear-filters").addEventListener("click", () => {
        search.value = "";
        selectPlatform("");
        search.focus();
    });
    document.querySelector(".search").hidden = false;
    document.querySelector(".toolbar").hidden = false;
    filterTools();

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
})();
