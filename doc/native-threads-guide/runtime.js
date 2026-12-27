"use strict";

function directCall() {
    const before = state.timing === "before";
    const after = state.timing === "after";
    const argument = before ? 2 : 1;
    const free = after ? 1 : 2;
    const move = when => state.timing === when ? [[2, "x <- 2"]] : [];
    code("api-example", [
        [0, "options(threads = 1L)"],
        [0, "x <- 1"],
        [0, "f <- function(y) y + 1"],
        [0, "g <- function() x"],
        [0, "hold <- function() repeat {}"],
        [0, "gate <- background(hold)"],
        ...move("before"),
        [1, "a <- background(f, x)"],
        [1, "b <- background(g)"],
        ...move("queued"),
        [0, "cancel(gate)"],
        [0, "out <- c(wait(a), wait(b))"],
        ...move("after"),
        [0, "out"]
    ], 2);
    get("pool-size").textContent = "Caller + 1 worker · shared objects";
    const event = (title, text, tone) => '<div class="binding-event" data-tone="' + tone +
        '"><b>' + title + '</b><span>' + text + '</span></div>';
    const write = event("Rebind", "x ← 2", "copy");
    get("flow").innerHTML = (before ? write : "") +
        event("Submit", "f gets " + argument + " · g keeps its environment", "main") +
        (state.timing === "queued" ? write : "") +
        event("Run f", argument + " + 1 = " + (argument + 1), "worker") +
        event("Run g", "Look up x → " + free, "worker") + (after ? write : "");
    get("runtime-state").textContent = "The caller reads x when it submits the argument to f. " +
        "The worker reads x when g runs. " + (before ? "Both reads see 2." :
        after ? "Both reads see 1." : "The first read sees 1 and the second sees 2.");
    get("api-answer").innerHTML = "Returned vector<code>c(" + (argument + 1) + ", " + free + ")</code>";
}

function runtime() {
    get("timing").hidden = state.api !== "direct";
    if (state.api === "direct") return directCall();
    const serial = state.api === "serial";
    const background = state.api === "async";
    code("api-example", [
        [0, "options(threads = " + (serial ? 1 : 2) + "L)"],
        [0, "x <- rep(1:4, 250000L)"],
        [0, "count <- function(i, values) sum(values >= i)"],
        [0, ""],
        ...(background ? [
            [1, "a <- background(count, 2L, x)"],
            [1, "b <- background(count, 4L, x)"],
            [0, "x <- NULL"],
            [0, "c(wait(a), wait(b))"]
        ] : [[1, "mtlapply(1:4, count, x)"]])
    ], 1);
    get("pool-size").textContent = serial ? "1 thread · 1 heap" : "Caller + 2 workers · shared objects";
    const lane = (label, tone, items) => '<div class="flow-line" data-tone="' + tone +
        '"><b>' + label + '</b>' + items.map(s => '<span>' + s + '</span>').join("") + '</div>';
    const call = i => '<code>count(' + i + ', x)</code>';
    const caller = lane("Caller", "main", serial ? [1,2,3,4].map(call) : background ?
        ["Submit", "Other R code", "Wait"] : ["Submit", "Wait for results", "Join"]);
    const workers = background ?
        lane("Worker 1", "worker", [call(2)]) + lane("Worker 2", "worker", [call(4)]) :
        lane("Worker 1", "worker", [call(1), call(3)]) + lane("Worker 2", "worker", [call(2), call(4)]);
    get("flow").innerHTML = caller + (serial ? "" : workers) +
        '<div class="flow-buffer"><b>x</b> 1, 2, 3, 4, … <span>4 MB · ' +
        (serial ? "private" : "read-only input") + '</span></div>';
    get("runtime-state").textContent = serial ?
        "No worker starts. At width one the caller runs all four calls in sequence using R’s lapply loop." :
        background ?
        "The caller gets two futures. Even after it drops x, both jobs can finish reading the original data. Each wait retrieves one count." :
        "The caller evaluates x once before the map starts. Each free worker takes the next input. A fast worker can take several in a row. The caller returns the counts in input order.";
    get("api-answer").innerHTML = background ?
        "Returned vector<code>c(750000L, 250000L)</code>" :
        "Returned list<code>list(1000000L, 750000L, 500000L, 250000L)</code>";
}

lab({api: runtime, timing: runtime});
