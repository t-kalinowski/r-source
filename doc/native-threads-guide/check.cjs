// Run the offline document in a real browser. Only exercise visible controls.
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
        const url = pathToFileURL(path.join(__dirname, "_site", "index.html")).href;
        await page.goto(url);
        await page.context().setOffline(true);
        page.setDefaultTimeout(3000);
        const button = name => page.getByRole("button", { name, exact: true });
        const click = name => button(name).click();
        const visible = text => page.getByText(text).first().waitFor();
        const screenshot = async name => {
            if (process.argv[2])
                await page.screenshot({ path: path.join(process.argv[2], name + ".png") });
        };
        async function example(index, check) {
            await button("Copy code").nth(index).click();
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
        for (const width of [1440, 900, 390, 320]) {
            await page.setViewportSize({ width, height: width > 900 ? 960 : 844 });
            await page.goto(url);
            await page.reload();
            await page.getByRole("heading", {name: "Native threads in R", exact: true}).waitFor();
            await page.getByRole("link", {name: "R 4.6.2 / Runtime guide", exact: true}).waitFor();
            assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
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
            const borrow = page.getByText("What changes when a worker reads a list?", {exact: true});
            await borrow.click();
            await visible(/65,536 vectors/);
            assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
            await borrow.click();
            await page.getByRole("link", {name: "Memory"}).click();
            await screenshot("share-" + width);
            await click("3 Write");
            await visible(/copy-on-modify/);
            await click("Worker update");
            await visible(/Worker 2 changes/);
            await click("4 Wait");
            await visible(/adopts/);
            await screenshot("adopt-" + width);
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
                ["Return a", ["a Shared"]],
                ["Build b", ["a Shared", "b Local", "tmp Local", "tmp Local"]],
                ["Local GC", ["a Shared", "b Local"]],
                ["Full GC", ["Free", "b Shared"]]
            ];
            for (const [stage, used] of stages) {
                await click(stage);
                const items = await slots.getByRole("listitem").allInnerTexts();
                const expected = used.concat(Array(6 - used.length).fill("Free"));
                assert.deepEqual(items.map(s => s.replace(/\s+/g, " ")), expected);
                assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
                if (stage === "Build b") await screenshot("reuse-" + width);
            }
            await click("One worker");
            await click("Parent fails");
            await visible(/thread_dependency_error/);
            await click("Both succeed");
            await click("Two workers");
            await visible(/other work here/);
            await click("Dynamic wait");
            await visible(/holds its slot/);
            await click("One worker");
            await visible(/already published/);
            await click("Parent fails");
            await visible(/wait\(b\) fails/);
            await click("Two workers");
            await click("Both succeed");
            await click("Direct continuation");
            await visible(/as soon as b/);
            await screenshot("schedule-" + width);
            await click("Lexical lookup");
            await visible(/free variable/);
            await click("60 futures");
            await visible(/the 60 jobs/);
            await visible(/While the session runs R, workers can read ordinary bindings directly/);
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
            const collectionDetails = page.getByText("When does GC stop all workers?", {exact: true});
            await collectionDetails.click();
            const selector = page.getByRole("group", {name: "Workers during automatic GC"});
            const table = page.getByRole("table", {name: "Automatic collections in 30 batches"});
            const run = (await page.locator("#run-note").innerText()).match(/(\d{4}-\d\d-\d\d) · build (\w+)/);
            const measurements = await readFile(path.join(__dirname, "../../tests/native-thread/evidence",
                run[1] + "-" + run[2], "collections.csv"), "utf8");
            const [header, ...samples] = measurements.trim().split("\n").map(line => line.split(","));
            for (const n of [1, 2, 3, 4, 5]) {
                await selector.getByRole("button", {name: String(n), exact: true}).click();
                const rows = await table.locator("tbody tr").evaluateAll(rows =>
                    rows.map(row => Array.from(row.cells, cell => cell.textContent)));
                const workloads = ["pi", "bootstrap", "allocate", "both", "return"];
                assert.equal(rows.length, workloads.length);
                for (const [i, key] of workloads.entries()) {
                    const batch = samples.filter(r => r[1] === key && Number(r[2]) === n);
                    assert.equal(batch.length, 30);
                    const sum = name => batch.reduce((acc, r) => acc + Number(r[header.indexOf(name)]), 0);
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
            const serial = await page.locator("#serial tr").evaluateAll(rows =>
                rows.map(row => Array.from(row.cells, cell => cell.textContent)));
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
            await page.getByText("Local writes and shared bindings", {exact: true}).click();
            await visible("out$item3$square");
            await page.getByText("Packages, classes and native calls", {exact: true}).click();
            await visible(/44 needed no exclusive access, 41 resumed/);
            await page.getByText("Sys.time()", {exact: true}).waitFor();
            await page.getByText("Shiny and Plumber", {exact: true}).click();
            await visible(/ExtendedTask/);
            assert.deepEqual(await page.locator("pre:visible").evaluateAll(examples =>
                examples.filter(e => e.scrollWidth > e.clientWidth).map(e => e.innerText)), [],
                "Code examples should be readable without horizontal scrolling at " + width + "px");
            assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
        }
        await page.setViewportSize({width: 1350, height: 920});
        await page.goto(url);
        await page.reload();
        for (const [when, answer] of [["Before submission", "c(3, 2)"],
                                       ["While queued", "c(2, 2)"],
                                       ["After both calls", "c(2, 1)"]]) {
            await click("Direct call");
            await click(when);
            await example(0, "stopifnot(identical(answer, " + answer + "))");
        }
        for (const mode of ["Serial map", "Parallel map", "Background"]) {
            await click(mode);
            await example(0, mode === "Background" ?
                "stopifnot(identical(answer, c(750000L, 250000L)))" :
                "stopifnot(identical(answer, as.list(c(1000000L, 750000L, 500000L, 250000L))))");
        }
        for (const mode of ["R assignment", "Rebind x"]) {
            await click(mode);
            await example(1, "stopifnot(identical(answer, c(8e6, 9, 2)))");
        }
        await click("Worker update");
        await example(1, "stopifnot(identical(answer, c(8e6, 2, 9)), " +
            'thread_info(b)[["adopted_bytes"]] >= 32e6)');
        for (const kind of ["Direct continuation", "Dynamic wait"]) {
            await click(kind);
            await click("Both succeed");
            for (const workers of ["One worker", "Two workers"]) {
                await click(workers);
                await example(2, "stopifnot(answer == 97L, resolved(total))");
            }
            await click("Parent fails");
            await example(2, kind === "Dynamic wait" ?
                'stopifnot(identical(class(answer)[[1L]], "thread_error"), grepl("failed", conditionMessage(answer)))' :
                'stopifnot(inherits(answer, "thread_dependency_error"))');
        }
        await page.getByText("How to reproduce the comparison", {exact: true}).click();
        const saved = page.waitForEvent("download");
        await click("Save benchmark medians as CSV");
        const csv = await readFile(await (await saved).path(), "utf8");
        assert.equal(csv.trim().split("\n").length, 70);
        assert.match(csv, /map_argument,0,60,[^,]+,1\.000000,/);
        assert.match(csv, /session_requests/);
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
