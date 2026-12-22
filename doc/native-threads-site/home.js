"use strict";

const get = id => document.getElementById(id);
const release = get("release").href;
const version = document.body.dataset.version;

function choices(selector, select) {
    const buttons = [...document.querySelectorAll(selector)];
    for (const button of buttons) {
        button.onclick = () => {
            for (const other of buttons) {
                other.setAttribute("aria-pressed", other.textContent === button.textContent);
            }
            select(button.textContent);
        };
    }
    buttons.find(b => b.getAttribute("aria-pressed") === "true").click();
}

const mapRows = [...get("pi-map").querySelectorAll("tbody tr")];
get("reference").textContent = mapRows[0].cells[1].textContent;

function explainScaling(n) {
    const { ms, worker } = document.querySelector("[data-size]:not([hidden])").dataset;
    const times = ms.split(",").map(Number);
    const width = n === 1 ? "1 thread" : n + " threads";
    const comparison = n === 1 ?
        "At 1 thread, mtlapply() uses lapply() in the session." :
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

choices("#metric button", value => {
    get("elapsed").hidden = value === "Speedup";
    get("speedup").hidden = value !== "Speedup";
});

choices("#draw-metric button", value => {
    get("draw-requests").hidden = value === "Time";
    get("draw-times").hidden = value !== "Time";
});

// Use the speedups displayed in the timing tables, including hidden rows.
const profile = get("finding").dataset;
const curves = {
    "Bootstrap": {
        a: ["17,408 values", '[data-size="17408"] table'],
        b: ["272 values", '[data-size="272"] table'],
        note: `Both runs return 200 means. In a separate five-worker profile, starting and finishing the map took ${profile.small} of the time for 272 values and ${profile.large} for 17,408. Larger samples spend more time drawing numbers.`
    },
    "Estimate π": {
        a: ["One map", "#pi-map table"],
        b: ["60 futures", "#pi-futures table"],
        note: `Both runs draw three million points. At five threads we counted a median of ${profile.visits} requests to the session in each case. The caller still submits and collects 60 futures individually. A map shares that setup across calls.`
    },
    "R loops": {
        a: ["Lookup", "#speedup", 2],
        b: ["Argument", "#speedup", 1],
        note: "Why does Lookup exceed 5×? The loop already runs faster on a single worker than in the session. The chart includes that difference in the speedup. Passing the number as an argument finishes sooner at every thread count."
    }
};
choices("#curves button", name => {
    const {a, b, note} = curves[name];
    const series = [b, a].map(([label, selector, column = 2]) => {
        const rows = [...document.querySelector(selector).tBodies[0].rows].slice(-5);
        return {label, gains: rows.map(row => row.cells[column].textContent)};
    });
    const ceiling = Math.ceil(Math.max(5, ...series.flatMap(s => s.gains.map(parseFloat))));
    const x = i => 40 + 105 * i;
    const y = gain => 232 - 200 * gain / ceiling;
    const lines = [1, 2, 3, 4, 5].map((n, i) =>
        `<text x="${x(i)}" y="255" text-anchor="middle">${n}</text>`);
    for (let n = 1; n <= ceiling; n++)
        lines.push(`<path d="M40 ${y(n)}H460" stroke="var(--line)"/>
            <text x="27" y="${y(n)+5}" text-anchor="end">${n}×</text>`);
    lines.push(`<path d="M40 232H460" stroke="var(--line)"/>
        <path d="M40 ${y(1)}L460 ${y(5)}" stroke="var(--muted)" stroke-width="2" stroke-dasharray="6 5"/>`);
    const description = [name + " speedup over lapply at 1 through 5 threads."];
    function draw({label, gains}, color, circle) {
        description.push(label + " " + gains.join(", ") + ".");
        const points = gains.map((value, i) => [x(i), y(parseFloat(value))]);
        const markers = points.map(([x, y]) => circle ?
            `<circle cx="${x}" cy="${y}" r="5.5"/>` :
            `<rect x="${x-5}" y="${y-5}" width="10" height="10"/>`);
        lines.push(`<g fill="${color}">
            <polyline points="${points.join(" ")}" fill="none" stroke="${color}" stroke-width="3"/>
            ${markers.join("")}
            <text x="475" y="${points.at(-1)[1]+5}" font-weight="650">${gains.at(-1)}</text>
        </g>`);
    }
    draw(series[0], "#b45124", false);
    draw(series[1], "var(--teal)", true);
    get("growth").setAttribute("aria-label", description.join(" "));
    get("growth").innerHTML = `<g fill="var(--muted)">${lines.join("")}</g>`;
    get("curve-a").textContent = a[0];
    get("curve-b").textContent = b[0];
    get("finding").textContent = note;
});

const phaseCase = get("phase-case");
phaseCase.onchange = () => {
    get("publish-note").hidden = phaseCase.value !== "writes";
    for (const body of document.querySelectorAll("[data-case]")) {
        body.hidden = body.dataset.case !== phaseCase.value;
        if (!body.hidden) get("phase-note").textContent = body.dataset.detail;
    }
};
phaseCase.onchange();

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

document.querySelector('a[href="#timings"]').onclick = () => { get("timings").open = true; };

const processor = get("processor");
const workdir = '-v "${PWD}:/work:ro" -w /work r-threads:' + version;
get("mount-command").textContent = "docker run --rm -it " + workdir;
const instructions = {
    "Ubuntu 24.04": "In the download directory, install alongside your usual R and start a clean session.",
    "macOS": "Start Docker Desktop. In Terminal, run these commands in the download folder to open a Linux R console.",
    "Windows": "Open PowerShell in the download folder. Start Docker Desktop with Linux containers, then run these commands.",
    "Other Linux": "Start Docker, then run these commands in the download directory to open an R console."
};
function installer() {
    const platform = get("platform").querySelector('[aria-pressed="true"]').textContent;
    const ubuntu = platform === "Ubuntu 24.04";
    const file = `r-threads-${version}-${processor.value}.${ubuntu ? "deb" : "tar.gz"}`;
    const url = release.replace("/tag/", "/download/") + "/" + file;
    get("download").href = url;
    get("filename").textContent = "Download " + file;
    get("instructions").textContent = instructions[platform];
    get("commands").textContent = ubuntu ?
        `sudo apt install ./${file}\n/opt/R/4.6.2-threads/bin/R --vanilla` :
        `docker load -i ${file}\ndocker run --rm -it r-threads:${version}`;
    get("compare").textContent = ubuntu ?
        "/opt/R/4.6.2-threads/bin/Rscript --vanilla compare.R" :
        `docker run --rm ${workdir} Rscript --vanilla compare.R`;
    get("rig").hidden = !ubuntu;
    get("mount").hidden = ubuntu;
    get("rig-commands").textContent = `sudo rig add --without-pak ${url}\nR-4.6.2-threads --vanilla`;
    get("remove").textContent = ubuntu ?
        "Quit R with q(). Run sudo apt remove r-4.6.2-threads or, if you used rig, sudo rig rm 4.6.2-threads." :
        `Quit with q(). Docker removes the container and its files on exit. To delete the image, run docker image rm r-threads:${version}.`;
}

choices("#platform button", platform => {
    const options = platform === "macOS" ?
        [["Apple silicon", "arm64"], ["Intel Mac", "amd64"]] :
        platform === "Windows" ? [["Intel / AMD x64", "amd64"]] :
        [["Intel / AMD", "amd64"], ["ARM64", "arm64"]];
    processor.replaceChildren(...options.map(([label, arch]) => new Option(label, arch)));
    processor.disabled = options.length === 1;
    installer();
});
processor.onchange = installer;

const packages = get("package");
const session = {
    match: "Matched stock R in all four scenarios.",
    locale_load: "Load the package before starting a job. Loading it during a job tried to change the locale.",
    locale_call: "During a job, the call tried to change the locale and failed even when loaded first."
};
packages.onchange = () => {
    const {call, active, error} = packages.selectedOptions[0].dataset;
    get("operation").textContent = call;
    get("in-session").textContent = session[active];
    get("in-worker").textContent = error || "Matched stock R.";
};
packages.value = "withr";
packages.onchange();

for (const button of document.querySelectorAll(".snippet button")) {
    button.onclick = async () => {
        const code = button.closest(".snippet").querySelector("code");
        await navigator.clipboard.writeText(code.innerText);
        button.textContent = "Copied";
        setTimeout(() => { button.textContent = "Copy"; }, 1800);
    };
}
