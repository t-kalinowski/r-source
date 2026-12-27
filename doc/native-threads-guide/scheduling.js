"use strict";

function scheduling() {
    const two = state.workers === "2";
    const fail = state.outcome === "fail";
    const direct = state.dependency === "direct";
    const nested = state.dependency === "nested";
    const options = [0, "options(threads = " + state.workers + "L)"];
    const submit = fail ? 'b <- background(stop("failed"))' :
        direct ? "b <- background(41L)" : "b <- background(6L * 7L)";
    const block = (name, start, span, style) =>
        '<b data-tone="worker" class="' + style + '" style="grid-column:' +
        start + ' / span ' + span + '">' + name + '</b>';
    const lane = (name, work) => '<div class="lane"><div class="label">' + name +
        '</div><div class="track">' + work + '</div></div>';
    const caller = lane("Caller", block("Available for other work", 1, 6, "free"));
    const jobB = (start, span) => block(fail ? "b fails" : "b", start, span, fail ? "failure" : "");
    if (nested) {
        code("dag-example", [
            options,
            [1, "total <- background({"],
            [2, "    " + submit],
            [1, "    a <- sum(1:10)"],
            [3, "    a + wait(b)"],
            [1, "})"],
            [4, "wait(total)"]
        ], fail ? 2 : 3);
        get("dag-note").textContent = "Worker 1 submits b, computes a and then waits for b.";
        const parent = block("submit", 1, 2, "") + block("a", 3, 1, "") +
            (two ? block("wait", 4, 2, "parked") : jobB(4, 2)) +
            block(fail ? "err" : "add", 6, 1, fail ? "failure" : "");
        get("lanes").innerHTML = caller + lane("Worker 1", parent) +
            (two ? lane("Worker 2", jobB(3, 3)) : "");
        get("schedule-state").innerHTML = (fail ?
            "<strong>wait(b) fails</strong>Waiting for total signals the same <code>thread_error</code>. " :
            "<strong>The result is 97</strong>") +
            (two ? "Here worker 2 runs b while worker 1 computes a. Worker 1 can run other calls while total waits for b." :
                "At wait(b), worker 1 parks total and runs b on a separate stack. It resumes total after the session publishes the result.");
        return;
    }
    code("dag-example", [
        options,
        [1, "a <- background(sum(1:10))"],
        [2, submit],
        ...(direct ? [[3, "total <- then(b, `+`, 1L)"]] : [
            [3, "total <- background({"],
            [3, "    wait(a) + wait(b)"],
            [3, "})"]
        ]),
        [0, "# Do other work here before waiting."],
        [4, direct ? "wait(a) + wait(total)" : "wait(total)"]
    ], fail ? 2 : 3);
    get("dag-note").textContent = direct ?
        "then() declares one dependency. The caller adds the two results." :
        "The worker evaluates each wait() when it reaches that part of the expression.";
    const a = block("a", 1, two && !direct ? 4 : 3, "");
    const b = jobB(two ? 1 : 4, 2);
    if (!direct) {
        const wait = two ? block("wait", 3, 2, "parked") : "";
        const add = block(fail ? "err" : "add", two ? 5 : 6, two ? 2 : 1, fail ? "failure" : "");
        get("lanes").innerHTML = caller + lane("Worker 1", a + (two ? "" : b + add)) +
            (two ? lane("Worker 2", b + wait + add) : "");
        get("schedule-state").innerHTML = (fail ?
            "<strong>wait(b) fails</strong>The expression runs. Waiting for total signals a <code>thread_error</code>. " :
            "<strong>The result is 97</strong>") +
            (two ? "Here total releases its slot while waiting for a, then resumes on worker 2 and reads b." :
                "Here the session has already published both results when the expression starts.");
        return;
    }
    const join = fail ? "" : block("+1", two ? 3 : 6, 1, "join");
    get("lanes").innerHTML = caller +
        lane("Worker 1", a + (two ? "" : b) + (two ? "" : join)) +
        (two ? lane("Worker 2", b + join) : "");
    get("schedule-state").innerHTML = fail ?
        "<strong>The dependent job never runs</strong>Waiting for total signals a <code>thread_dependency_error</code>. The independent job a can still finish." :
        "<strong>The result is 97</strong>" +
        "The continuation can add 1 as soon as b succeeds. " +
        (two ? "It can overlap with a." : "Here the same worker runs a, b and the addition in sequence.");
}

lab({workers: scheduling, outcome: scheduling, dependency: scheduling});
