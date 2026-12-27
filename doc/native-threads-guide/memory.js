"use strict";

function wire(from, to, color) {
    return '<path d="M' + from + ',0 C' + from + ',28 ' + to + ',26 ' + to + ',50"' +
        ' fill="none" stroke="' + color + '" stroke-width="1.65" vector-effect="non-scaling-stroke"/>' +
        '<path d="M' + (to - 5) + ',45 l5,7 5,-7" fill="none" stroke="' + color +
        '" stroke-width="1.65" vector-effect="non-scaling-stroke"/>';
}

function memory() {
    const step = Number(state.step);
    const rebind = state.mode === "rebind";
    const edit = state.mode === "edit";
    const active = step > 1;
    const changed = step > 2;
    const done = step === 4;
    const lines = [
        [1, "options(threads = 2L)"],
        [1, "x <- rep(2, 4e6)"],
        ...(edit ? [
            [1, "edit <- function(z) {"],
            [3, "    z[1] <- 9"],
            [1, "    z"],
            [1, "}"]
        ] : []),
        [2, "a <- background(sum, x)"],
        [2, "b <- background(" + (edit ? "edit" : "identity") + ", x)"],
        ...(edit ? [] : [[3, rebind ? "x <- 9" : "x[1] <- 9"]]),
        [4, "y <- wait(b)"],
        [4, "c(wait(a), x[1], y[1])"]
    ];
    code("r-example", lines, step);
    const heads = [
        ["main", "Caller", changed && !edit ? "x[1] = 9" : "x[1] = 2"],
        [active ? "worker" : "idle", "Worker 1", !active ? "idle" : "sum(x)"],
        [active ? "worker" : "idle", "Worker 2", !active ? "idle" : edit ? "edit(x)" : "return x"]
    ];
    let buffers = [["main", "Original · 32 MB", "[2, 2, …, 2]"]];
    let routes = [[96, 300, "var(--blue)"]];
    if (changed && edit) {
        buffers = [["main", "Original · 32 MB", "[2, 2, …, 2]"], ["worker", "Private z · 32 MB", "[9, 2, …, 2]"]];
        routes = [[96, 96, "var(--blue)"], [300, 200, "var(--teal)"], [504, 452, "var(--teal)"]];
    } else if (changed) {
        buffers = [["main", rebind ? "New x · 8 B" : "New x · 32 MB", rebind ? "[9]" : "[9, 2, …, 2]"],
                   ["worker", "Original · 32 MB", "[2, 2, …, 2]"]];
        routes = [[96, 147, "var(--blue)"], [300, 411, "var(--teal)"], [504, 495, "var(--teal)"]];
    } else if (active) {
        buffers = [["worker", "Shared data · 32 MB", "[2, 2, …, 2]"]];
        routes = [[96, 210, "var(--blue)"], [300, 300, "var(--teal)"], [504, 390, "var(--teal)"]];
    }
    if (done) {
        heads[0][2] = edit ? "x[1]=2 y[1]=9" : "x[1]=9 y[1]=2";
        heads[1] = ["idle", "Worker 1", "finished"];
        heads[2] = ["idle", "Worker 2", "finished"];
        buffers = [buffers[0], [buffers.at(-1)[0], "y · 32 MB", buffers.at(-1)[2]]];
        routes = [[72, 147, "var(--blue)"], [120, 452, "var(--teal)"]];
    }
    const row = (items, cls) => '<div class="memory-row">' + items.map(([tone, title, detail]) =>
        '<div class="' + cls + '" data-tone="' + tone + '"><b>' + title + '</b><code>' + detail +
        '</code></div>').join("") + '</div>';
    get("heaps").innerHTML = row(heads, "interpreter") +
        '<svg class="wires" aria-hidden="true" viewBox="0 0 600 54" preserveAspectRatio="none">' +
        routes.map(route => wire(...route)).join("") + '</svg>' + row(buffers, "payload");
    get("payload-note").textContent = !active ? "No jobs submitted" :
        changed && !rebind ? "32 MB copied on write" : "0 payload bytes copied";
    let heading, detail;
    if (step === 1) {
        heading = "Four million doubles, eight bytes each";
        detail = "The caller owns the vector and its R header. The worker pool starts when the first job is submitted.";
    } else if (step === 2) {
        heading = "One header and one buffer";
        detail = "Both jobs receive the original R vector. The collector traces the queued arguments and the workers’ live references.";
    } else if (done && edit) {
        heading = "The result is 8,000,000 · 2 · 9";
        detail = "The worker publishes its new vector without moving it. The caller now has both the original x and the modified y.";
    } else if (done) {
        heading = "The result is 8,000,000 · 9 · 2";
        detail = "The sum uses the original values. Worker 2 returns the original vector itself. The result needs no new storage for its elements.";
    } else if (edit) {
        heading = "Worker 2 changes its local z";
        detail = "Copy-on-modify gives the worker a private vector. Worker 1 still sums the original values and the caller’s x stays unchanged.";
    } else if (rebind) {
        heading = "The caller gives x a new binding";
        detail = "The name x now refers to a single number. Both jobs still hold the original vector. Neither job needs a copy.";
    } else {
        heading = "R makes a private copy for the caller";
        detail = "Passing x as an argument marks the original vector as shared. Ordinary copy-on-modify gives the caller a new x. Both jobs keep the original storage.";
    }
    get("memory-state").innerHTML = "<strong>" + heading + "</strong>" + detail;
}

function slots() {
    const stages = {
        start: [["a", "tmp", "tmp"], [], "The first call creates <code>a</code> and two temporary objects. Only this worker can reach them."],
        publish: [["a", "tmp", "tmp"], ["a", "tmp"], "The caller keeps <code>a</code>. The finished call publishes its allocations together. Shared GC can reclaim the two temporaries."],
        next: [["a", "tmp", "tmp", "b", "tmp b", "tmp b"], ["a", "tmp"], "The second call builds <code>b</code> in the free tail of the same page while the caller still holds <code>a</code>."],
        local: [["a", "tmp", "tmp", "b"], ["a", "tmp"], "The worker still needs <code>b</code>. Its local collector reclaims this call’s two temporaries. Shared slots from the previous call wait for shared GC."],
        full: [[null, null, null, "b"], ["b"], "The caller has received <code>b</code> and dropped the last reference to <code>a</code>. Shared GC can recycle <code>a</code> and the first call’s temporaries."]
    };
    const [values, shared, note] = stages[state.slots];
    get("slots").innerHTML = Array.from({length: 6}, (_, i) => {
        const name = values[i];
        if (!name) return '<li data-tone="idle">Free</li>';
        const visible = shared.includes(name);
        return '<li data-tone="' + (visible ? "main" : "worker") + '"><b>' + name +
            '</b> ' + (visible ? "Shared" : "Local") + '</li>';
    }).join("");
    get("slot-note").innerHTML = note;
}

lab({mode: memory, step: memory, slots});
