"use strict";

const data = JSON.parse(get("measurements").textContent);
const fmt = n => n.toLocaleString("en-US", {maximumFractionDigits: 1});
const parallel = data.parallel;
const workloads = {
    argument: "Each of 60 compiled R loops adds a supplied argument 131,072 times.",
    lexical: "The same 60 loops now read a free variable in the closure’s environment for each addition.",
    allocate: "Each of 60 jobs builds and indexes 16,384 two-element lists.",
    tiny: "40 maps of 200 integer increments. Elapsed time covers all 40 maps.",
    gc: "The caller enters a native routine and requests a full collection with one active reader per worker. Bars show the time those readers spent parked for GC."
};

function performanceChart() {
    const work = state.workload;
    const gc = work === "gc";
    const selectable = !gc && work !== "tiny";
    get("submission").hidden = !selectable;
    const jobs = selectable && state.submission === "jobs";
    const samples = gc ? parallel.joint_gc : jobs ?
        {0: parallel["map_" + work][0], ...parallel["jobs_" + work]} : parallel["map_" + work];
    const widths = Object.keys(samples).map(Number);
    const best = widths.reduce((a, b) => samples[a].elapsed_ms <= samples[b].elapsed_ms ? a : b);
    const metric = gc ? "gc_pause_ms" : "speedup";
    const max = Math.max(...widths.map(width => samples[width][metric]));
    get("workload").textContent = workloads[work] + (!selectable ? "" : jobs ?
        " Each call gets its own future. Even at width one, a worker runs the calls." :
        " At width one, the caller runs the map. At larger widths, workers claim one input at a time.");
    get("bar-label").textContent = gc ? "GC pause" : "Speedup vs stock";
    get("parallel").innerHTML = widths.map(width => {
        const s = samples[width];
        const label = width || "Stock";
        const style = width === 0 ? "stock" : s.speedup < 0.995 ? "slower" : "";
        return '<tr class="' + style + '"><th scope="row">' + label + '</th><td>' +
            '<div class="bar"><div><i style="--pct:' + (s[metric] / max * 100) + '%"></i></div><b>' +
            (gc ? fmt(s.gc_pause_ms) + ' ms' : s.speedup.toFixed(2) + '×') +
            '</b></div></td><td>' + fmt(s.elapsed_ms) +
            ' ms</td><td>' + Math.round(s.rss_kib / 1024) + ' MiB</td></tr>';
    }).join("");
    const four = samples[4];
    if (gc) {
        get("finding").textContent = "At four workers the session took " + fmt(four.park_ms * 1000) +
            " µs to park readers and held them for " + fmt(four.gc_pause_ms) +
            " ms during GC. Ordinary worker collections run independently.";
    } else if (jobs) {
        const local = four.collections ?
            fmt(four.collections) + " local collections took " + fmt(four.collection_ms) +
            " ms. These times can overlap." : "There were no local collections.";
        get("finding").textContent = "At four workers the 60 jobs performed " + fmt(four.requests) +
            " operations on shared state. " + fmt(four.session_requests) + " went to the session. " +
            "While the session runs R, workers can read ordinary bindings directly. " +
            "Across jobs, " + fmt(four.timed_requests) + " timed requests took " + fmt(1000 * four.request_ms) +
            " µs. Direct reads skip the timer. " + local;
    } else if (samples[5].elapsed_ms === samples[0].elapsed_ms) {
        get("finding").textContent = "Stock R and five workers had the same median of " +
            fmt(samples[0].elapsed_ms) + " ms. The 1 ms clock resolution limits what we can tell about short maps.";
    } else if (best > 1) {
        get("finding").textContent = "The shortest median time was " + fmt(samples[best].elapsed_ms) +
            " ms with " + best + " workers. At four workers the map took " + fmt(four.elapsed_ms) +
            " ms, compared with " + fmt(samples[0].elapsed_ms) + " ms for stock R.";
    } else {
        get("finding").textContent = "At this size, scheduling costs more than parallelism saves. Five workers took " +
            fmt(samples[5].elapsed_ms) + " ms compared with " + fmt(samples[0].elapsed_ms) + " ms for stock R.";
    }
    get("sample-head").innerHTML = "<tr><th>Workers</th><th>Elapsed range</th><th>CPU</th>" +
        (jobs ? "<th>Summed GC</th>" : "") + "</tr>";
    get("samples").innerHTML = widths.map(w => {
        const s = samples[w];
        return '<tr><th scope="row">' + (w || "Stock") + "</th><td>" +
            fmt(s.min_ms) + "–" + fmt(s.max_ms) + " ms</td><td>" +
            fmt(s.cpu_ms) + " ms</td>" + (jobs ? "<td>" + (w ? fmt(s.collection_ms) + " ms" : "—") + "</td>" : "") + "</tr>";
    }).join("");
    get("gc-note").hidden = !jobs;
}

function examples() {
    const names = {pi_map: "π map", pi_futures: "π futures", bootstrap: "Bootstrap", loops: "Argument",
                   lexical: "Free variable", uneven: "Uneven", tiny: "Tiny maps", allocate: "List loop"};
    get("example-times").innerHTML = Object.entries(names).map(([key, name]) => {
        const [stock, before, now] = data.examples[key][state.demowidth];
        return '<tr><th scope="row">' + name + '</th><td>' + stock.toFixed(2) +
            '</td><td>' + before.toFixed(2) + '</td><td>' + now.toFixed(2) +
            '</td><td>' + (stock / now).toFixed(2) + '×</td></tr>';
    }).join("");
    get("example-method").innerHTML = state.demowidth === "1" ?
        'At width one, <code>mtlapply()</code> would run in the caller. To time one real worker, the map rows use <code>wait(background(lapply, ...))</code>. The π futures row still submits 60 jobs.' :
        'At this width, <code>mtlapply()</code> distributes inputs across ' + state.demowidth +
        ' workers. The π futures row submits each simulation separately with <code>background()</code>.';
    const pages = {scalar: "One integer", closure: "Closure", cells: "Large list", temporary: "Temporary lists"};
    get("page-counts").innerHTML = Object.entries(pages).map(([key, name]) => {
        const [jobs, before, now] = data.pages[key][state.demowidth];
        return '<tr><th scope="row">' + name + '</th><td>' + fmt(jobs) +
            '</td><td>' + fmt(before) + '</td><td>' + fmt(now) + '</td></tr>';
    }).join("");
}

function collections() {
    const names = {pi: "π simulation", bootstrap: "Bootstrap", allocate: "List loop",
                   both: "List loop + caller", return: "Return vectors"};
    get("collections").innerHTML = Object.entries(names).map(([key, name]) => {
        const s = data.collections[key][state.gcwidth];
        const percent = 100 * s.joint_ms / s.elapsed_ms;
        const share = percent > 0 && percent < 0.01 ? "&lt;0.01%" : percent.toFixed(2) + "%";
        return '<tr><th scope="row">' + name + '</th><td>' + fmt(s.private) +
            '</td><td>' + fmt(s.young) + '</td><td>' + fmt(s.joint) + '</td><td>' +
            share + '</td></tr>';
    }).join("");
}

function evidence() {
    get("caller-run").textContent = data.callerRun;
    get("caller-build").textContent = "Build " + data.callerRun.slice(11);
    get("caller").innerHTML = [["argument", "Argument"], ["free", "Free variable"]].map(([id, label]) => {
        const [wait, busy] = data.caller[id];
        return '<tr><th scope="row">' + label + '</th><td>' + wait.toFixed(1) +
            ' ms</td><td>' + busy.toFixed(1) + ' ms</td></tr>';
    }).join("");
    get("write-median").textContent = data.caller.write[0].toFixed(1) + " µs";
    get("write-p99").textContent = data.caller.write[1].toFixed(1) + " µs";
    const names = {
        arithmetic_loop: "Arithmetic loop", closures: "Closures", allocations: "Allocations",
        vector_arithmetic: "Vector arithmetic", environment_lookup: "Environment lookup"
    };
    get("serial").innerHTML = Object.entries(names).map(([id, name]) => {
        const elapsed = mode => fmt(data.serial[mode][id]);
        const stock = data.serial.baseline[id];
        const percent = 100 * (data.serial.candidate[id] - stock) / stock;
        const change = (percent > 0 ? "+" : "") + percent.toFixed(1) + "%";
        return '<tr><th scope="row">' + name + '</th><td>' + elapsed("baseline") +
            '</td><td>' + elapsed("candidate") + '</td><td>' + elapsed("idle") +
            '</td><td>' + change + '</td></tr>';
    }).join("");
    const micros = s => fmt(s.elapsed_ms * 1000 / s.units);
    get("startup").textContent = "With four warm workers, submitting 1,000 jobs took about " +
        micros(parallel.submit[4]) + " µs per submission. Repeating submit and wait 500 times took about " +
        micros(parallel.round_trip[4]) + " µs per round trip. These are per-call averages from the median batch.";
    const borrow = parallel.borrow_32MB[4];
    const produce = parallel.produce_32MB[4];
    get("transfer").textContent = "At that width, 100 jobs returned the same 32 MB input. The median of the highest local memory use per batch was " +
        fmt(borrow.peak_job_bytes / 1024) + " KiB. The session adopted " +
        fmt(borrow.adopted_bytes) + " bytes. A separate job that added 2 to the vector produced " +
        fmt(produce.adopted_bytes) + " adopted bytes, including the new vector’s header.";
    get("run-note").textContent = "Five samples per width · " + data.run.slice(0, 10) +
        " · build " + data.run.slice(11) + ". Times and RSS are medians. RSS includes the whole process and earlier allocations. Speedups compare equal work with stock lapply().";
}

function download() {
    const fields = ["units", "elapsed_ms", "speedup", "min_ms", "max_ms", "cpu_ms", "rss_kib",
                    "peak_kib", "requests", "session_requests", "timed_requests", "request_ms", "first_request_us", "collections", "collection_ms",
                    "peak_job_bytes", "adopted_bytes", "park_ms", "gc_pause_ms", "native_pause_ms"];
    const rows = [["workload", "workers", ...fields].join(",")];
    for (const [workload, series] of Object.entries(parallel)) {
        for (const [width, sample] of Object.entries(series)) {
            const values = fields.map(k => k === "speedup" ? sample[k]?.toFixed(6) :
                sample[k] === undefined ? "" : Number(sample[k].toFixed(6)));
            rows.push([workload, width, ...values].join(","));
        }
    }
    const url = URL.createObjectURL(new Blob([rows.join("\n") + "\n"], {type:"text/csv"}));
    const link = document.createElement("a");
    link.href = url;
    link.download = "r-native-threads-" + data.run + ".csv";
    link.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
}

get("download").addEventListener("click", download);
evidence();
lab({workload: performanceChart, submission: performanceChart, gcwidth: collections, demowidth: examples});
