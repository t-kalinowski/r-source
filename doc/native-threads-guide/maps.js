"use strict";

const mapRows = [...get("pi-map").querySelectorAll("tbody tr")];
get("reference").textContent = mapRows[0].cells[1].textContent;

function explainScaling(n) {
    const { ms, worker } = document.querySelector("[data-size]:not([hidden])").dataset;
    const times = ms.split(",").map(Number);
    const width = n === 1 ? "1 thread" : n + " threads";
    const comparison = n === 1 ?
        "At 1 thread, mtlapply() runs in the session." :
        `At ${width}, linear speedup would give ${(times[0] / n).toFixed(2)} ms. We measured ${times[n].toFixed(2)} ms.`;
    get("scale-note").textContent = comparison +
        ` Running all 200 calls on one worker took ${worker} ms, including dispatch and return.`;
}

// The schedule is illustrative. The times come from the recorded map.
choices("#workers button, .timings button", value => {
    const n = Number(value);
    explainScaling(n);
    for (const rows of document.querySelectorAll("tbody[data-threads]"))
        rows.hidden = rows.dataset.threads !== value;
    get("request-width").textContent = n === 1 ? "1 thread" : n + " threads";
    get("request-note").textContent = n === 1 ?
        "Everything runs in the caller. Select two or more threads to see which operations need the session." :
        "The 12 cache writes and 12 option changes still go to the session. Workers now handle ordinary lookups, S3 dispatch and string interning directly.";
    for (const label of document.querySelectorAll(".count")) label.textContent = value;
    const selected = mapRows.find(row => row.cells[0].textContent === value);
    get("duration").textContent = selected.cells[1].textContent;
    get("gain").textContent = selected.cells[2].textContent;
    get("gain").classList.toggle("slower", selected.cells[2].classList.contains("slower"));
    const colors = ["#087467", "#265a99", "#be592a", "#805394", "#99711c"];
    const paths = [];
    const nodes = [];
    const step = Math.min(59, 232 / (n - 1));
    const calls = 60 / n;
    const pitch = 214 / (calls - 2);
    for (let lane = 0; lane < n; lane++) {
        const y = 142 + step * (lane - (n - 1) / 2);
        const ink = colors[lane];
        paths.push(`<path d="M29 142 C108 142 78 ${y} 133 ${y} H407 C462 ${y} 432 142 511 142"
                          stroke="${ink}" fill="none" stroke-width="3.5"/>`);
        for (let i = 0; i < calls; i++) {
            const index = i * n + (lane + i) % n + 1;
            const label = i === 0 || i === calls - 1;
            const x = label ? (i === 0 ? 122 : 418) : 163 + (i - .5) * pitch;
            const width = label ? 64 : Math.min(12, pitch * .68);
            const height = label ? 34 : Math.min(16, pitch);
            nodes.push(`<g transform="translate(${x},${y})">
                <title>f(${index})</title>
                <rect x="${-width / 2}" y="${-height / 2}" width="${width}" height="${height}"
                      rx="${height / 2}" fill="${ink}"/>
                ${label ? `<text y="5" font-size="15" fill="white">f(${index})</text>` : ""}
            </g>`);
        }
    }
    get("schedule").innerHTML = paths.join("") + nodes.join("") +
        '<circle cx="29" cy="142" r="9"/><circle cx="511" cy="142" r="9"/>' +
        '<text x="29" y="173">1:60</text><text x="511" y="173">list</text>';
    get("setting").textContent = "options(threads = " + n + "L)";
    get("explanation").textContent = n === 1 ? "Serial map in the session." :
        "Each free worker takes the next input.";
});

choices("#method button", value => {
    const jobs = value === "60 futures";
    get("pi-map").hidden = get("map-call").hidden = jobs;
    get("pi-futures").hidden = get("future-calls").hidden = !jobs;
    get("method-note").textContent = jobs ?
        "Submit all 60 calls before waiting. At one thread, a single worker runs them in turn." :
        "At one thread, mtlapply() runs in the session. Otherwise, each worker takes one input at a time.";
});

choices("#draw-metric button", value => {
    get("draw-requests").hidden = value === "Time";
    get("draw-times").hidden = value !== "Time";
});

const size = get("sample-size");
size.onchange = () => {
    for (const panel of document.querySelectorAll("[data-size]")) {
        panel.hidden = panel.dataset.size !== size.value;
    }
    explainScaling(Number(get("workers").querySelector("[aria-pressed=true]").textContent));
    const copies = Number(size.value) / 272;
    get("repeat-data").textContent = copies === 1 ? "" : `\nminutes <- rep.int(minutes, ${copies}L)`;
    get("limits").textContent = size.selectedOptions[0].dataset.limits;
    get("size-note").hidden = copies > 1;
    get("repeat-note").hidden = copies === 1;
};
size.onchange();
