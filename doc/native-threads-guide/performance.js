"use strict";

choices("#metric button", value => {
    get("elapsed").hidden = value === "Speedup";
    get("speedup").hidden = value !== "Speedup";
});

const profile = get("finding").dataset;
const curves = {
    "Bootstrap": {
        a: ["17,408 values", profile.largeSample],
        b: ["272 values", profile.smallSample],
        note: `Both runs return 200 means. In a separate five-worker profile, starting and finishing the map took ${profile.small} of the time for 272 values and ${profile.large} for 17,408. Larger samples spend more time drawing numbers.`
    },
    "Estimate π": {
        a: ["One map", profile.map],
        b: ["60 futures", profile.jobs],
        note: `Both runs draw three million points. At five threads we counted a median of ${profile.visits} requests to the session in each case. The caller still submits and collects 60 futures individually. A map shares that setup across calls.`
    },
    "R loops": {
        a: ["Lookup", profile.lexical],
        b: ["Argument", profile.loops],
        note: `Why does Lookup exceed 5×? In a separate test the entire loop took ${profile.worker} ms on one worker and ${profile.serial} ms in the session. The chart includes that difference in the speedup. Passing the number as an argument finishes sooner at every thread count.`
    }
};
choices("#curves button", name => {
    const {a, b, note} = curves[name];
    const series = [b, a].map(([label, values]) => ({label, gains: values.split(",")}));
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

choices("#runner button", runner => {
    get("compare").textContent = get("runner").dataset[runner.toLowerCase()];
});
