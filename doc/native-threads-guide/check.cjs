// Run the offline website in a real browser. Only exercise visible controls.
const { chromium } = require("playwright");
const { pathToFileURL } = require("node:url");
const path = require("node:path");
const assert = require("node:assert/strict");
const { readFile } = require("node:fs/promises");
const { execFileSync } = require("node:child_process");

async function main() {
    const browser = await chromium.launch({
        executablePath: process.env.CHROME,
        args: ["--password-store=basic"]
    });
    try {
        const page = await browser.newPage({ reducedMotion: "reduce" });
        await page.context().grantPermissions(["clipboard-read", "clipboard-write"]);
        const errors = [];
        page.on("pageerror", e => errors.push(e.message));
        page.on("request", req => {
            if (/^https?:/.test(req.url())) errors.push(req.url());
        });
        const site = process.env.R_THREADS_SITE || path.join(__dirname, "_site");
        const url = pathToFileURL(path.join(site, "index.html")).href;
        await page.goto(url);
        await page.context().setOffline(true);
        page.setDefaultTimeout(3000);
        const button = name => page.getByRole("button", { name, exact: true });
        const click = name => button(name).click();
        const main = page.getByRole("main");
        const sidebar = page.getByRole("navigation").filter({
            has: page.getByRole("link", { name: "Overview", exact: true })
        });
        async function visit(name) {
            assert.deepEqual(await main.locator("pre:visible").evaluateAll(examples =>
                examples.filter(e => e.scrollWidth > e.clientWidth).map(e => e.innerText)), [],
                "Code should fit the page at " + page.viewportSize().width + "px on " + page.url());
            if (await button("Toggle sidebar navigation").isVisible())
                await click("Toggle sidebar navigation");
            await sidebar.getByRole("link", { name, exact: true }).click();
            await main.getByRole("heading", { name, level: 1, exact: true }).waitFor();
            await page.waitForLoadState("load");
        }
        const visible = text => page.getByText(text).first().waitFor();
        const screenshot = async name => {
            if (process.argv[2])
                await page.screenshot({ path: path.join(process.argv[2], name + ".png") });
        };
        async function example(check) {
            await button("Copy code").click();
            await page.getByText("Copied", {exact: true}).waitFor();
            const code = await page.evaluate(() => navigator.clipboard.readText());
            assert.match(code, /^options\(threads = [12]L\)/);
            if (process.env.NATIVE_RSCRIPT) {
                execFileSync(process.env.NATIVE_RSCRIPT, ["--vanilla", "-"], {
                    input: "options(warn = 2)\nanswer <- tryCatch({\n" + code +
                        "\n}, error = identity)\n" + check + "\n",
                    timeout: 30000
                });
            }
            await page.getByText("Copied", {exact: true}).waitFor({state: "hidden"});
        }
        await sidebar.getByText("Getting started", {exact: true}).waitFor();
        await sidebar.getByText("Development", {exact: true}).waitFor();
        await main.getByRole("heading", {name: "Native threads in R", level: 1}).waitFor();
        assert.match(await main.innerText(), /experimental fork of R 4\.6\.2/i);
        assert.match(await main.innerText(), /one R session/i);
        assert.equal(await main.getByText("When does R look up x?").count(), 0);
        await click("Sequential");
        await visible(/one at a time/);
        await main.getByText("lapply(1:4, fit)", {exact: true}).waitFor();
        await click("Parallel");
        await visible("mtlapply(1:4, fit)");
        await main.getByRole("link", {name: "Get started", exact: true}).click();
        await main.getByRole("heading", {name: "First steps", level: 1}).waitFor();
        await page.waitForLoadState("load");
        if (process.env.NATIVE_RSCRIPT) {
            const examples = await main.locator("pre code.r").allInnerTexts();
            assert.equal(examples.length, 4);
            execFileSync(process.env.NATIVE_RSCRIPT, ["--vanilla", "-"], {
                input: examples.join("\n") +
                    "\nstopifnot(identical(models, serial), identical(first, serial[[1]]))\n"
            });
        }
        await visit("Runtime design");
        for (const file of ["src/library/base/R/threads.R", "src/main/threads.c", "src/main/apply.c"]) {
            const link = main.getByRole("link", {name: path.basename(file), exact: true});
            assert.ok((await link.getAttribute("href")).endsWith("/" + file));
        }
        await visit("Installation");
        await visit("Benchmarks");
        const build = (await page.locator("#run-note").innerText()).match(/(\d{4}-\d\d-\d\d) · build (\w+)/);
        const folder = path.join(__dirname, "../../tests/native-thread/evidence", build[1] + "-" + build[2]);
        async function csvRows(name, directory = folder) {
            const text = await readFile(path.join(directory, name + ".csv"), "utf8");
            const [keys, ...rows] = text.trim().replaceAll('"', "").split("\n").map(x => x.split(","));
            return rows.map(row => Object.fromEntries(keys.map((key, j) => [key, row[j]])));
        }
        const examples = await csvRows("examples");
        const refs = await csvRows("stock");
        const reuse = await csvRows("pages");
        const packages = JSON.parse(await readFile(path.join(folder, "packages.json"), "utf8"));
        const cells = table => table.locator("tbody tr").evaluateAll(rows =>
            rows.map(row => Array.from(row.cells, cell => cell.textContent)));
        await visit("Limits and integration");
        assert.deepEqual(await cells(page.locator("table.package-paths")),
            Object.entries(packages.standard.worker_paths).map(([n, v]) =>
                [n, v.jobs, v.no_pause, v.resumed, v.promoted].map(String)));
        function median(values) {
            const samples = values.map(Number).sort((a, b) => a - b);
            const mid = samples.length / 2;
            return (samples[mid - 1] + samples[mid]) / 2;
        }
        const samples = await csvRows("collections");
        await visit("Benchmarks");
        const callerRun = await page.locator("#caller-run").textContent();
        const callerFolder = path.join(path.dirname(folder), callerRun);
        const reads = (await csvRows("readers", callerFolder)).filter(r => r.mode === "after" && r.sample !== "0");
        const writes = (await csvRows("writers", callerFolder)).filter(r => r.mode === "after" &&
            r.sample !== "0" && r.work === "read" && r.width === "5");
        for (const width of [1440, 900, 390, 320]) {
            await page.setViewportSize({ width, height: width > 900 ? 960 : 844 });
            await page.goto(url);
            await page.reload();
            await main.getByRole("heading", {name: "Native threads in R", exact: true}).waitFor();
            assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
            await screenshot("home-" + width);
            await visit("Runtime design");
            await main.getByRole("heading", {name: "When does R look up x?"}).waitFor();
            await screenshot("guide-" + width);
            await visible(/reads x when g/);
            await click("Before submission");
            await visible("c(3, 2)");
            await click("After both calls");
            await visible("c(2, 1)");
            await click("While queued");
            await visible("c(2, 2)");
            await click("Serial map");
            await visible(/No worker starts/);
            await click("Background");
            await visible(/two futures/);
            await click("Parallel map");
            await visible(/next input/);
            assert.match(await page.locator("#runtime-state").innerText(),
                         /caller evaluates x on first use.*writes each count directly/);
            const borrow = page.getByText("What changes when a worker reads a list?", {exact: true});
            await borrow.click();
            await visible(/65,536 vectors/);
            assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
            await borrow.click();
            await visit("Memory management");
            await screenshot("share-" + width);
            await click("3 Write");
            await visible(/copy-on-modify/);
            await click("Worker update");
            await visible(/Worker 2 changes/);
            await click("4 Wait");
            await visible(/publishes its new vector without moving it/);
            await screenshot("publish-" + width);
            await click("3 Write");
            await click("Rebind x");
            await visible(/new binding/);
            await click("1 Allocate");
            await click("R assignment");
            await click("2 Share");
            await visible(/One header/);
            const slots = page.getByRole("list", {name: "Six slots on one page"});
            const stages = [
                ["Build a", ["a Local", "tmp Local", "tmp Local"]],
                ["Return a", ["a Shared", "tmp Shared", "tmp Shared"]],
                ["Build b", ["a Shared", "tmp Shared", "tmp Shared",
                             "b Local", "tmp b Local", "tmp b Local"]],
                ["Local GC", ["a Shared", "tmp Shared", "tmp Shared", "b Local"]],
                ["Full GC", ["Free", "Free", "Free", "b Shared"]]
            ];
            for (const [stage, used] of stages) {
                await click(stage);
                const items = await slots.getByRole("listitem").allInnerTexts();
                const expected = used.concat(Array(6 - used.length).fill("Free"));
                assert.deepEqual(items.map(s => s.replace(/\s+/g, " ")), expected);
                assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
                if (stage === "Build b") await screenshot("reuse-" + width);
            }
            await visit("Scheduling");
            await click("One worker");
            await click("b fails");
            await visible(/thread_dependency_error/);
            await click("Both succeed");
            await click("Two workers");
            await visible(/other work here/);
            await click("Dynamic wait");
            assert.match(await page.locator("#schedule-state").innerText(),
                         /releases its slot while waiting for a.*resumes on worker 2/);
            await click("One worker");
            await visible(/already published/);
            await click("b fails");
            await visible(/wait\(b\) fails/);
            await click("Nested future");
            assert.match(await page.locator("#schedule-state").innerText(),
                         /parks total.*runs b on a separate stack/);
            assert.equal(await page.locator("#lanes .lane").count(), 2);
            await click("Both succeed");
            await visible(/The result is 97/);
            await click("Two workers");
            await visible(/worker 2 runs b/);
            assert.equal(await page.locator("#lanes .lane").count(), 3);
            assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
            await screenshot("nested-" + width);
            await click("Direct continuation");
            await visible(/as soon as b/);
            await screenshot("schedule-" + width);
            await visit("Benchmarks");
            await click("Lexical lookup");
            await visible(/free variable/);
            await click("60 futures");
            await visible(/the 60 jobs/);
            await visible(/While the session runs R, workers can read ordinary bindings directly/);
            await visible(/timed requests took [\d,.]+ µs/);
            await screenshot("lookup-" + width);
            await click("Allocation");
            await page.getByText("CPU time and sample ranges", {exact: true}).click();
            await visible(/Summed GC/);
            await click("One map");
            await click("Tiny maps");
            await visible(/40 maps of 200/);
            const tiny = await page.locator("#parallel tr").evaluateAll(rows =>
                rows.map(row => row.cells[2].textContent));
            if (tiny[0] === tiny[5])
                await visible(/same median.*clock resolution/);
            await click("Explicit GC");
            await visible(/full collection/);
            await visible(/held them for [\d.]+ ms/);
            await click("R loops");
            await visible(/process CPU time/);
            await visible(/At width one, the caller runs the map/);
            await page.getByText("CPU time and sample ranges", {exact: true}).click();
            await screenshot("timings-" + width);
            const demoDetails = page.getByText("How do the examples compare with stock R?", {exact: true});
            await demoDetails.click();
            const demoWidth = page.getByRole("group", {name: "Workers in the examples"});
            const demoTable = page.getByRole("table", {name: "Median elapsed milliseconds for the examples"});
            const pageTable = page.getByRole("table", {name: "Fresh pages per batch of futures"});
            for (const n of ["1", "2", "3", "4", "5"]) {
                await demoWidth.getByRole("button", {name: n, exact: true}).click();
                const times = await cells(demoTable);
                const names = ["pi_map", "pi_futures", "bootstrap", "loops", "lexical", "uneven", "tiny", "allocate"];
                assert.equal(times.length, names.length);
                for (const [i, name] of names.entries()) {
                    const reference = name === "pi_futures" ? "pi_map" : name;
                    const stock = median(refs.filter(row => row.name === reference).map(row => row.ms));
                    const [old, current] = ["before", "after"].map(mode => median(examples
                        .filter(r => r.name === name && r.lane === n && r.mode === mode)
                        .flatMap(row => [1, 2, 3, 4, 5].map(j => row["ms." + j]))));
                    assert.deepEqual(times[i].slice(1), [stock.toFixed(2), old.toFixed(2),
                        current.toFixed(2), (stock / current).toFixed(2) + "×"], name);
                }
                const pages = await cells(pageTable);
                assert.equal(pages.length, 4);
                for (const [i, name] of ["scalar", "closure", "cells", "temporary"].entries()) {
                    const runs = reuse.filter(r => r.width === n && r.workload === name && r.sample !== "0");
                    const counts = ["before", "after"].map(mode => median(runs
                        .filter(r => r.mode === mode).map(r => r.pages)).toLocaleString("en-US"));
                    assert.deepEqual(pages[i].slice(1), [Number(runs[0].jobs).toLocaleString("en-US"), ...counts]);
                }
                assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
            }
            await demoTable.scrollIntoViewIfNeeded();
            await screenshot("examples-" + width);
            await demoDetails.click();
            const callerDetails = page.getByText("Can the caller keep working?", {exact: true});
            await callerDetails.click();
            const caller = page.getByRole("table", {name: "One future, 2,097,152 additions"});
            await visible("Build " + callerRun.slice(11));
            for (const [i, id] of ["argument", "free"].entries()) {
                const times = ["FALSE", "TRUE"].map(active => median(reads
                    .filter(r => r.id === id && r.active === active).map(r => r.ms)));
                assert.deepEqual((await cells(caller))[i].slice(1), times.map(n => n.toFixed(1) + " ms"));
            }
            for (const key of ["median", "p99"]) {
                const value = page.locator("#write-" + key);
                await value.waitFor();
                assert.equal(await value.innerText(), median(writes.map(r => r[key])).toFixed(1) + " µs");
            }
            assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
            await caller.scrollIntoViewIfNeeded();
            await screenshot("caller-" + width);
            await callerDetails.click();
            const collectionDetails = page.getByText("When does GC stop all workers?", {exact: true});
            await collectionDetails.click();
            const selector = page.getByRole("group", {name: "Workers during automatic GC"});
            const table = page.getByRole("table", {name: "Automatic collections in 30 batches"});
            for (const n of [1, 2, 3, 4, 5]) {
                await selector.getByRole("button", {name: String(n), exact: true}).click();
                const rows = await cells(table);
                const workloads = ["pi", "bootstrap", "allocate", "both", "return"];
                assert.equal(rows.length, workloads.length);
                for (const [i, key] of workloads.entries()) {
                    const batch = samples.filter(r => r.workload === key && Number(r.width) === n);
                    assert.equal(batch.length, 30);
                    const sum = name => batch.reduce((acc, r) => acc + Number(r[name]), 0);
                    const paused = 100 * sum("joint_ms") / sum("elapsed_ms");
                    assert.deepEqual(rows[i].slice(1), [
                        ...["private", "young", "joint"].map(k => sum(k).toLocaleString("en-US")),
                        paused > 0 && paused < 0.01 ? "<0.01%" : paused.toFixed(2) + "%"
                    ], key);
                }
            }
            assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
            await table.scrollIntoViewIfNeeded();
            await screenshot("gc-" + width);
            await collectionDetails.click();
            await page.getByText("Serial overhead", {exact: true}).click();
            await visible("Environment lookup");
            await visible("Four idle");
            const serial = await cells(page.locator("table.serial"));
            assert.equal(serial.length, 5);
            for (const [name, stock, noPool, idle, change] of serial) {
                assert.ok(Number(stock) > 0 && Number(noPool) > 0 && Number(idle) > 0);
                const percent = 100 * (noPool - stock) / stock;
                assert.equal(change, (percent > 0 ? "+" : "") + percent.toFixed(1) + "%", name);
            }
            await page.locator("table.serial").scrollIntoViewIfNeeded();
            await screenshot("serial-" + width);
            await page.getByText("Scheduling and data movement", {exact: true}).click();
            await visible(/32,000,048/);
            await visit("Limits and integration");
            await page.getByText("Local writes and shared bindings", {exact: true}).click();
            await visible("out$item3$square");
            await page.getByText("Packages, classes and native calls", {exact: true}).click();
            await visible(/Exclusive access during the package tests/);
            await visible(/26 operations/);
            await page.locator("table.package-paths").scrollIntoViewIfNeeded();
            await screenshot("packages-" + width);
            await page.getByText("Sys.time()", {exact: true}).waitFor();
            await main.getByRole("heading", {name: "Shiny and Plumber"}).waitFor();
            await visible(/ExtendedTask/);
            assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
        }
        await page.setViewportSize({width: 1350, height: 920});
        await visit("Runtime design");
        for (const [when, answer] of [["Before submission", "c(3, 2)"],
                                       ["While queued", "c(2, 2)"],
                                       ["After both calls", "c(2, 1)"]]) {
            await click("Direct call");
            await click(when);
            await example("stopifnot(identical(answer, " + answer + "))");
        }
        for (const mode of ["Serial map", "Parallel map", "Background"]) {
            await click(mode);
            await example(mode === "Background" ?
                "stopifnot(identical(answer, c(750000L, 250000L)))" :
                "stopifnot(identical(answer, as.list(c(1000000L, 750000L, 500000L, 250000L))))");
        }
        await visit("Memory management");
        for (const mode of ["R assignment", "Rebind x"]) {
            await click(mode);
            await example("stopifnot(identical(answer, c(8e6, 9, 2)))");
        }
        await click("Worker update");
        await example("stopifnot(identical(answer, c(8e6, 2, 9)), " +
            'thread_info(b)[["peak_heap_bytes"]] >= 32e6)');
        await visit("Scheduling");
        for (const kind of ["Direct continuation", "Dynamic wait", "Nested future"]) {
            await click(kind);
            await click("Both succeed");
            for (const workers of ["One worker", "Two workers"]) {
                await click(workers);
                await example("stopifnot(answer == 97L, resolved(total))");
            }
            await click("b fails");
            await example(kind !== "Direct continuation" ?
                'stopifnot(identical(class(answer)[[1L]], "thread_error"), grepl("failed", conditionMessage(answer)))' :
                'stopifnot(inherits(answer, "thread_dependency_error"))');
        }
        await visit("Benchmarks");
        await page.getByText("How to reproduce the comparison", {exact: true}).click();
        const saved = page.waitForEvent("download");
        await click("Save benchmark medians as CSV");
        const csv = await readFile(await (await saved).path(), "utf8");
        assert.equal(csv.trim().split("\n").length, 70);
        assert.match(csv, /map_argument,0,60,[^,]+,1\.000000,/);
        assert.match(csv, /session_requests,timed_requests,request_ms/);
        assert.match(csv, /peak_job_bytes,adopted_bytes/);
        const medians = csv.trim().split("\n").slice(1).map(line => line.split(","));
        for (const [workload, n, units, ms, speedup] of medians) {
            assert.ok(Number(n) >= 0 && Number(n) <= 5);
            if (!/^(map_|jobs_)/.test(workload)) continue;
            assert.equal(Number(units), workload === "map_tiny" ? 40 : 60);
            const name = workload.replace("jobs_", "map_");
            const stock = medians.find(row => row[0] === name && row[1] === "0");
            assert.equal(speedup, (Number(stock[3]) / Number(ms)).toFixed(6));
        }
        assert.deepEqual(errors, []);
        console.log("Offline guide passed at four widths. No script errors or network requests.");
    } finally {
        await browser.close();
    }
}
main().catch(e => { console.error(e); process.exitCode = 1; });
