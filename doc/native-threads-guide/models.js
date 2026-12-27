"use strict";

choices("#method-models button", method => {
    const parallel = method === "Parallel";
    get("models").classList.toggle("sequential", !parallel);
    get("fit-code").textContent = parallel ? "mtlapply(1:4, fit)" : "lapply(1:4, fit)";
    get("fit-note").textContent = parallel ?
        "With four workers, R can fit all four lines at once. The results stay in input order." :
        "R fits the lines one at a time. Each call finishes before the next one starts.";
});
