// Test the published interface and run the copied examples in the packaged R.
const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const { readFile } = require("node:fs/promises");
const { createServer } = require("node:http");
const { once } = require("node:events");
const path = require("node:path");
const { chromium } = require("playwright");

async function main() {
    const [site, version] = process.argv.slice(2);
    // Exercise real downloads and the Pages project path on a local origin.
    const types = { html: "text/html", css: "text/css", js: "text/javascript", R: "text/plain",
        json: "application/json", svg: "image/svg+xml", woff: "font/woff" };
    const server = createServer(async (request, response) => {
        const pathname = new URL(request.url, "http://localhost").pathname;
        const file = pathname.slice("/r-source/".length) || "index.html";
        if (!pathname.startsWith("/r-source/") || !types[path.extname(file).slice(1)]) {
            response.writeHead(404).end();
            return;
        }
        response.setHeader("Content-Type", types[path.extname(file).slice(1)]);
        response.end(await readFile(path.join(site, file)));
    });
    const browser = await chromium.launch({ executablePath: process.env.CHROME });
    try {
        server.listen(0, "127.0.0.1");
        await once(server, "listening");
        const page = await browser.newPage();
        const run = (input, ...args) => execFileSync("docker",
            ["run", "--rm", "-i", "r-threads:" + version, "Rscript", "--vanilla", "-", ...args],
            { input, encoding: "utf8" });
        await page.context().grantPermissions(["clipboard-read", "clipboard-write"]);
        const errors = [];
        page.on("pageerror", error => errors.push(error.message));
        const button = name => page.getByRole("button", { name, exact: true });
        const main = page.getByRole("main");
        const link = name => main.getByRole("link", { name, exact: true });
        const clipboard = () => page.evaluate(() => navigator.clipboard.readText());
        const url = "http://127.0.0.1:" + server.address().port + "/r-source/";
        const sidebar = page.getByRole("navigation").filter({
            has: page.getByRole("link", {name: "Overview", exact: true})
        });
        async function visit(name) {
            if (await button("Toggle sidebar navigation").isVisible())
                await button("Toggle sidebar navigation").click();
            const target = sidebar.getByRole("link", { name, exact: true });
            const destination = await target.evaluate(a => a.href);
            await target.click();
            await main.getByRole("heading", {name, level: 1, exact: true}).waitFor();
            await page.waitForLoadState("load");
            assert.equal(page.url(), destination);
        }
        const release = "https://github.com/t-kalinowski/r-source/releases/download/native-threads-" + version;
        for (const [query, title] of [["Shiny", "Limits and integration"], ["tracemem", "Background jobs"]]) {
            await page.goto(url);
            await page.getByRole("searchbox").fill(query);
            await page.getByRole("option").filter({hasText: title}).click({timeout: 3000});
            await main.getByRole("heading", {name: title, level: 1, exact: true}).waitFor();
            await main.getByText(query, {exact: false}).first().waitFor({timeout: 3000});
        }
        await page.goto(url);
        await link("Get started").click();
        await main.getByRole("heading", {name: "First steps", level: 1}).waitFor();
        await page.waitForLoadState("load");
        assert.equal(page.url(), url + "first-steps.html");
        const lesson = await main.locator("pre code.r").allInnerTexts();
        assert.equal(lesson.length, 4);
        run(lesson.join("\n") + "\nstopifnot(identical(models, serial), identical(first, serial[[1]]))\n");
        await visit("Packages");
        assert.match(await main.innerText(), /stock R 4\.6\.2 and build edd2341600/);
        assert.match(await main.innerText(), /2,218 answers matched stock R byte for byte/);
        const overlap = page.getByText("Did the workers run at the same time?", { exact: true });
        assert.equal(await overlap.count(), 1);
        await overlap.click();
        const evidence = await overlap.locator("..").innerText();
        assert.match(evidence, /earlier study on build c6c8fefdf3/);
        assert.match(evidence, /16 expressions/);
        assert.match(evidence, /36 of 48 runs with two workers/);
        assert.match(evidence, /48 of 48 with five/);
        assert.match(evidence, /70,896 answers/);
        assert.match(evidence, /82 of 96.*magrittr/);
        await overlap.click();
        const table = name => page.getByRole("table", { name, exact: true });
        const access = table("Which jobs needed exclusive access?");
        assert.equal(await access.count(), 1);
        assert.deepEqual(await access.getByRole("columnheader").allTextContents(),
            ["Batch size", "1", "2", "5"]);
        assert.deepEqual(await access.getByRole("rowheader").allTextContents(),
            ["No exclusive access", "Resumed after host calls", "Exclusive to the end", "Total jobs"]);
        assert.deepEqual(await access.getByRole("cell").allTextContents(),
            ["45", "84", "210", "41", "78", "191", "114", "186", "469", "200", "348", "870"]);
        await visit("Parallel maps");
        const random = await main.locator("pre code.r").innerText();
        run(random + "\nstopifnot(identical(a, b))\n");
        const map = table("Estimate π with mtlapply");
        const futures = table("Estimate π with 60 futures");
        const bootstrap = table("Bootstrap 200 means");
        const size = page.getByRole("combobox", { name: "Values per resample" });
        assert.equal(await size.count(), 1);
        assert.equal(await size.inputValue(), "272");
        const widths = ["1", "2", "3", "4", "5"];
        const data = "https://github.com/t-kalinowski/r-source/blob/native-threads-" + version +
            "/tests/native-thread/evidence/examples/README.md";
        assert.equal(await link("Samples and method").getAttribute("href"), data);
        assert.equal(await link("Bootstrap profile").getAttribute("href"), data + "#what-changed");
        assert.equal(await link("See the π example").count(), 1);
        await link("See the π example").click();
        assert.equal(page.url(), url + "maps.html#simulation");
        for (const t of [map, bootstrap]) {
            assert.deepEqual(await t.getByRole("rowheader").allTextContents(), ["lapply", ...widths]);
        }
        const row = (t, n) => t.getByRole("row").filter({
            has: button("Use " + n + (n === 1 ? " thread" : " threads"))
        });
        const samples = async file => {
            const csv = await readFile(path.join(__dirname, "../../tests/native-thread/evidence/examples", file), "utf8");
            const [names, ...rows] = csv.trim().replaceAll('"', '').split("\n");
            const keys = names.split(",");
            const text = ["method", "name", "mode", "series", "case", "build", "when", "revision"];
            return rows.map(line => Object.fromEntries(line.split(",").map((v, i) =>
                [keys[i], text.includes(keys[i]) ? v : Number(v)])));
        };
        await visit("Performance");
        const lookup = page.getByText("How workers find list()", { exact: true });
        assert.equal(await lookup.count(), 1);
        await lookup.click();
        const lists = table("Building lists with five workers");
        const order = (await samples("long-maps/shared-lookup.csv"))
            .filter(row => row.series === "order" && row.mode === "five");
        const times = ["cold", "warm"].flatMap(state => ["bd8c3c0f12", "1564cc5917"].map(build =>
            order.find(row => row.case === state && row.build === build).median_ms.toFixed(2) + " ms"));
        assert.deepEqual(await lists.getByRole("rowheader").allTextContents(), ["Worker", "Session"]);
        assert.deepEqual(await lists.getByRole("cell").allTextContents(), times);
        assert.equal(await link("Lookup measurements").getAttribute("href"),
                     data.replace("README.md", "long-maps/shared-lookup.md"));
        await lookup.click();
        await visit("Parallel maps");
        const extra = page.getByText("How much extra work do the threads do?", { exact: true });
        assert.equal(await extra.count(), 1);
        await extra.click();
        const work = table("Instructions for 200 resamples of 272 values");
        const entries = await samples("instruction-current.csv");
        assert.ok(entries.every(r => r.name === "boot" && r.revision === "c6c8fefdf3"));
        const countsByMode = ["1", "worker", "2", "3", "4", "5"].map(mode => {
            const counts = entries.filter(r => r.mode === mode).map(r => r.total);
            assert.equal(counts.length, 3);
            return counts.sort((a, b) => a - b)[1];
        });
        assert.deepEqual(await work.getByRole("rowheader").allTextContents(),
            ["Session", "One worker", "2 workers", "3 workers", "4 workers", "5 workers"]);
        assert.deepEqual(await work.getByRole("cell").allTextContents(), countsByMode.flatMap((count, i) => [
            (count / 1e6).toFixed(2) + " M",
            i ? (100 * (count / countsByMode[0] - 1)).toFixed(2) + "%" : "—"
        ]));
        const profileText = await extra.locator("..").innerText();
        assert.ok(profileText.includes(entries[0].revision));
        const five = entries.filter(r => r.mode === "5").sort((a, b) => a.total - b.total)[1];
        for (const n of [five.session, five.total - five.session])
            assert.ok(profileText.includes((n / 1e6).toFixed(2) + " million"));
        await extra.click();
        const results = (await Promise.all([1,2,3].map(i => samples("run" + i + ".csv")))).flat();
        const median = (n, field) => {
            const values = results.filter(o => o.threads === n).map(o => o[field]).sort((a,b) => a-b);
            assert.equal(values.length, 15);
            return values[7];
        };
        const stock = (await Promise.all([1,2,3].map(i => samples("stock" + i + ".csv")))).flat();
        assert.equal(stock.length, 15);
        const stockMedian = field => stock.map(o => o[field]).sort((a,b) => a-b)[7];
        const baseline = page.getByText("Compare these examples with stock R 4.6.2", {exact: true});
        assert.equal(await baseline.count(), 1);
        await baseline.click();
        const comparisonTable = table("Simulation and bootstrap against stock R");
        assert.deepEqual(await comparisonTable.getByRole("rowheader").allTextContents(),
            ["Stock lapply", "Fork lapply", "5 workers", "vs stock"]);
        const recorded = (key, digits) => [
            ...[stockMedian(key), median(0, key), median(5, key)].map(ms => ms.toFixed(digits) + " ms"),
            (stockMedian(key) / median(5, key)).toFixed(2) + "×"
        ];
        const pi = recorded("pi_map", 1), boot = recorded("bootstrap", 2);
        assert.deepEqual(await comparisonTable.getByRole("cell").allTextContents(),
            pi.flatMap((value, i) => [value, boot[i]]));
        await baseline.click();
        const checkTimes = async (t, field, digits) => {
            for (const n of widths.map(Number)) {
                const ms = median(n, field);
                const ref = median(0, field === "pi_futures" ? "pi_map" : field);
                assert.deepEqual(await row(t, n).getByRole("cell").allTextContents(),
                                 [ms.toFixed(digits) + " ms", (ref / ms).toFixed(2) + "×"]);
            }
        };
        const metrics = ["loops", "lexical", "uneven", "tiny"];
        await checkTimes(bootstrap, "bootstrap", 2);
        await visit("Performance");
        assert.equal(await button("Speedup").count(), 1);
        await button("Speedup").click();
        const gains = table("Speedup over lapply in the fork");
        assert.deepEqual(await gains.getByRole("rowheader").allTextContents(), widths);
        const compare = (t, n) => t.getByRole("row").filter({
            has: page.getByRole("rowheader", { name: String(n), exact: true })
        }).getByRole("cell").allTextContents();
        for (const n of widths.map(Number))
            assert.deepEqual(await compare(gains, n), metrics.map(key =>
                (median(0, key) / median(n, key)).toFixed(2) + "×"));
        await button("Elapsed time").click();
        const durationTable = table("Median elapsed time in milliseconds");
        assert.equal(await durationTable.getByRole("columnheader", { name: "Uneven" }).count(), 1);
        assert.deepEqual(await durationTable.getByRole("rowheader").allTextContents(),
                         ["Stock R", "lapply", ...widths]);
        assert.deepEqual(await compare(durationTable, "Stock R"), metrics.map(key => stockMedian(key).toFixed(1)));
        assert.deepEqual(await compare(durationTable, "lapply"), metrics.map(key => median(0, key).toFixed(1)));
        for (const n of widths.map(Number))
            assert.deepEqual(await compare(durationTable, n), metrics.map(key => median(n, key).toFixed(1)));
        assert.equal(await page.getByText("Why isn’t speedup linear?", {exact: true}).count(), 1);
        const samplesBySize = (await Promise.all(
            [1, 2, 3].map(i => samples("scaling" + i + ".csv")))).flat();
        const largerMedian = n => {
            const values = samplesBySize.filter(o => o.size === 17408 && o.workers === n &&
                o.method !== "worker").map(o => o.ms).sort((a,b) => a-b);
            assert.equal(values.length, 15);
            return values[7];
        };
        const curve = field => widths.map(n => {
            const ref = median(0, field === "pi_futures" ? "pi_map" : field);
            return (ref / median(Number(n), field)).toFixed(2) + "×";
        });
        const phases = await samples("phases.csv");
        const jobs = await samples("cost.csv");
        const middle = values => {
            assert.equal(values.length, 15);
            return values.sort((a,b) => a-b)[7];
        };
        const breakdown = page.getByText("Where does one map spend its time?", {exact: true});
        assert.equal(await breakdown.count(), 1);
        await breakdown.click();
        const workload = page.getByRole("combobox", { name: "Five-worker map" });
        assert.equal(await workload.inputValue(), "bootstrap");
        const waitNote = page.getByRole("status", { name: "Session work during the map" });
        assert.equal(await waitNote.count(), 1);
        assert.match(await waitNote.innerText(), /0 session requests/);
        const publish = link("Download publish.R");
        assert.equal(await publish.count(), 0);
        await workload.selectOption("writes");
        assert.match(await waitNote.innerText(), /400 session requests/);
        assert.equal(await publish.count(), 1);
        const updateText = await publish.locator("..").innerText();
        const updates = await samples("publish.csv");
        for (const when of ["each", "after"]) {
            const ms = middle(updates.filter(s => s.when === when && s.width === 5).map(s => s.ms));
            assert.ok(updateText.includes(ms.toFixed(2) + " ms"));
        }
        assert.ok(updateText.includes("list2env()"));
        const saveUpdates = page.waitForEvent("download");
        await publish.click();
        const updateScript = await readFile(await (await saveUpdates).path(), "utf8");
        // Check every observation in the exported data, including the serial control.
        run(updateScript + `
            rows <- read.csv(commandArgs(TRUE))
            live <- rows$width > 1 & rows$when == "each"
            stopifnot(identical(unique(rows$width), 1:5),
                      identical(unique(rows$when), c("each", "after")),
                      all(table(rows$width, rows$when) == 15),
                      identical(rows$requests, ifelse(live, 400L, 0L)))
        `, "publish.csv");
        await workload.selectOption("bootstrap");
        assert.equal(await publish.count(), 0);
        await breakdown.click();
        await visit("Parallel maps");
        const writes = page.getByText("What changes when workers write?", {exact: true});
        assert.equal(await writes.count(), 1);
        await writes.click();
        const record = await samples("coordination.csv");
        const requests = table("Requests sent to the session");
        const costToggle = page.getByRole("group", { name: "Compare 12 draws" });
        assert.equal(await costToggle.count(), 1);
        const durations = table("Elapsed time for 12 draws");
        assert.deepEqual(await requests.getByRole("rowheader").allTextContents(),
                         ["Classed cache", "Plain cache", "mean()", "mean.default()"]);
        for (const n of widths.map(Number)) {
            await row(bootstrap, n).getByRole("button").click();
            const cells = (field, format) => ["classed", "plain", "generic", "direct"].flatMap(test =>
                ["63aab4ed51", entries[0].revision].map(build => format(middle(record.filter(s =>
                    s.case === test && s.build === build && s.workers === n)
                    .map(s => s[field])))));
            assert.deepEqual(await requests.getByRole("cell").allTextContents(),
                             cells("session_requests", value => value.toLocaleString("en-US")));
            const text = await writes.locator("..").innerText();
            assert.ok(text.includes(n === 1 ? "in the caller" : "12 cache writes"));
            await costToggle.getByRole("button", { name: "Time" }).click();
            assert.deepEqual(await durations.getByRole("cell").allTextContents(),
                             cells("ms", value => value.toFixed(2) + " ms"));
            assert.equal(await requests.isVisible(), false);
            await costToggle.getByRole("button", { name: "Session requests" }).click();
            assert.equal(await durations.isVisible(), false);
        }
        assert.equal(await link("See the measurements").getAttribute("href"),
                     data + "#bootstrap-coordination-before-and-after");
        const coordinationDownload = page.waitForEvent("download");
        await link("Download coordination.R").click();
        const script = await readFile(await (await coordinationDownload).path(), "utf8");
        const resultLog = run(script + `
            rows <- read.csv(commandArgs(TRUE)[2L])
            expected <- c("Classed cache" = 24L, "Plain cache" = 24L,
                          "Scores only, mean" = 0L, "Scores only, mean.default" = 0L)
            stopifnot(identical(rows$workers, rep(4L, 60)),
                      identical(rows$workload, rep(names(expected), each = 15)),
                      identical(rows$session_requests, rep(unname(expected), each = 15)))
        `, "4", "coordination.csv");
        assert.deepEqual(resultLog.trim().split(/\s+/).slice(-8),
            ["requests", "session_requests", "wait", "2002", "0", "poll", "2002", "0"]);
        const outside = work => middle(phases.filter(o => o.name === work && o.threads === 5)
            .map(o => 100 * (o.start + o.finish) / o.total)).toFixed(1) + "%";
        const visits = middle(jobs.filter(o => o.name === "pi" && o.mode === "futures").map(o => o.session));
        await visit("Performance");
        const explanation = page.getByRole("status", { name: "Scaling interpretation" });
        assert.equal(await explanation.count(), 1);
        assert.equal(await button("Bootstrap").count(), 1);
        for (const [name, first, second] of [
            ["Estimate π", curve("pi_map"), curve("pi_futures")],
            ["R loops", curve("lexical"), curve("loops")],
            ["Bootstrap", widths.map(n => (largerMedian(0) / largerMedian(Number(n))).toFixed(2) + "×"),
             curve("bootstrap")]
        ]) {
            await button(name).click();
            const message = await explanation.innerText();
            if (name === "Bootstrap")
                assert.ok(message.includes(outside("bootstrap")) && message.includes(outside("larger")));
            if (name === "Estimate π") assert.ok(message.includes(visits + " requests"));
            if (name === "R loops") for (const mode of ["worker", "serial"]) {
                const ms = middle(jobs.filter(o => o.name === "lookup" && o.mode === mode)
                                      .map(o => o.elapsed));
                assert.ok(message.includes(ms.toFixed(1) + " ms"));
            }
            const chart = page.getByRole("img", { name: name + " speedup", exact: false });
            const description = await chart.getAttribute("aria-label");
            const clipped = await chart.evaluate(svg => {
                const view = svg.viewBox.baseVal;
                return [...svg.querySelectorAll("circle, rect, text")].filter(el => {
                    const box = el.getBBox();
                    return box.x < 0 || box.y < 0 || box.x + box.width > view.width ||
                        box.y + box.height > view.height;
                }).map(el => el.outerHTML);
            });
            assert.deepEqual(clipped, [], name + " must show all points and labels");
            for (const line of [first, second]) {
                assert.ok(description.includes(line.join(", ")));
                assert.equal(await chart.getByText(line.at(-1), {exact: true}).count(), 1);
            }
        }
        assert.equal(await link("Read the profile").getAttribute("href"), data + "#why-isnt-speedup-linear");
        await breakdown.click();
        const phaseTable = table("Elapsed time inside one map");
        for (const name of new Set(phases.map(r => r.name))) {
            await workload.selectOption(name);
            const runs = phases.filter(r => r.name === name && r.threads === 5).sort((a,b) => a.total - b.total);
            assert.equal(runs.length, 15);
            const observed = runs[7];
            const note = await waitNote.innerText();
            assert.ok(note.includes(observed.session_requests + " session requests"));
            assert.ok(note.includes(observed.session_ms.toFixed(3) + " ms"));
            assert.deepEqual(await phaseTable.getByRole("rowheader").allTextContents(),
                ["Start", "Worker loop", "Spread", "Finish", "Total"]);
            assert.deepEqual(await phaseTable.getByRole("cell").allTextContents(),
                ["start", "loop", "spread", "finish", "total"].flatMap(k =>
                    [observed[k].toFixed(3) + " ms", (100 * observed[k] / observed.total).toFixed(1) + "%"]));
        }
        assert.equal(await link("How workers coordinate").getAttribute("href"),
            data + "#what-do-the-workers-have-to-coordinate");
        await breakdown.click();
        await visit("Parallel maps");
        const cost = page.getByRole("status", {name: "Bootstrap scaling"});
        assert.equal(await cost.count(), 1);
        const timings = new Set();
        for (const n of [1088, 4352, 17408, 272]) {
            await size.selectOption(String(n));
            const t = row(bootstrap, 5);
            timings.add(await t.getByRole("cell").first().innerText());
            await t.getByRole("button").click();
            const one = samplesBySize.filter(s => s.size === n && s.n === 200 && s.method === "worker");
            assert.equal(one.length, 15);
            const time = one.map(s => s.ms).sort((a,b) => a-b)[7];
            assert.ok((await cost.innerText()).includes(time.toFixed(2) + " ms"));
            assert.match(await cost.innerText(), /5 threads/);
            await button("Copy map example").click();
            const code = await clipboard();
            assert.ok(code.startsWith("options(threads = 5L)"));
            const result = run(code + "\nstopifnot(length(minutes) == " + n +
                ", identical(means, lapply(1:200, resample)))\n");
            const output = await page.getByRole("status", {name: "Bootstrap output"}).innerText();
            assert.deepEqual(result.trim().split(/\s+/), output.trim().split(/\s+/));
        }
        assert.equal(timings.size, 4);
        const counter = page.getByText("Count requests to the main thread", {exact: true});
        assert.equal(await counter.count(), 1);
        await counter.click();
        await button("Copy map example").click();
        const example = await clipboard();
        await button("Copy request counts").click();
        const profile = await clipboard();
        const warm = samplesBySize.filter(s => s.size === 272 && s.n === 200 && s.workers === 5);
        assert.equal(warm.length, 15);
        const reads = warm[0].requests;
        assert.equal(reads, 11805);
        assert.ok(warm.every(s => s.requests === reads && s.session_requests === 0));
        // Run the copied example alone. Then reserve one of two workers so exactly
        // one claims inputs, with one setup operation in place of the recorded five.
        const counts = run([example, profile,
            "expected <- lapply(1:200, resample)",
            "stopifnot(identical(means, expected))",
            "options(threads = 2L)",
            "resample <- compiler::cmpfun(resample)",
            "held <- background(repeat {})",
            'while (thread_status(held) == "queued") thread_poll()',
            'stopifnot(thread_status(held) == "running")',
            // The free worker may have missed the first map. Warm its S3 lookup.
            "stopifnot(identical(mtlapply(1L, resample), expected[1L]))",
            profile,
            "stopifnot(cancel(held), identical(means, expected))"
        ].join("\n")).trim().split(/\s+/);
        const parallel = counts.slice(-8, -4);
        assert.deepEqual(parallel.slice(0, 2), ["requests", "session_requests"]);
        assert.equal(parallel[3], "0");
        assert.deepEqual(counts.slice(-4), ["requests", "session_requests", String(reads - 4), "0"]);
        assert.match(await counter.locator("..").innerText(), new RegExp(reads.toLocaleString("en-US")));
        await row(bootstrap, 1).getByRole("button").click();
        await button("Copy map example").click();
        assert.match(await cost.innerText(), /in the session/);
        const serial = run(await clipboard() + "\n" + profile).trim().split(/\s+/);
        assert.deepEqual(serial.slice(-4), ["requests", "session_requests", "0", "0"]);
        for (const [mode, t, n] of [["60 futures", futures, 5], ["One map", map, 4]]) {
            await button(mode).click();
            await checkTimes(t, t === futures ? "pi_futures" : "pi_map", 1);
            await t.getByRole("button", {name: "Use " + n + " threads"}).click();
            await button("Copy simulation example").click();
            const code = await clipboard();
            assert.ok(code.startsWith("options(threads = " + n + "L)"));
            assert.equal(code.includes("background("), t === futures);
            assert.equal(code.includes("mtlapply("), t === map);
            run(code + "\nstopifnot(length(values) == 60L, abs(mean(unlist(values)) - 3.141704) < 1e-10)\n");
        }
        await visit("Background jobs");
        const chain = await main.locator("pre code.r").innerText();
        run(chain + "\nstopifnot(identical(wait(root), sqrt(5050)))\n");
        assert.equal(await link("Waiting and polling").getAttribute("href"),
                     data + "#futures-and-the-foreground-session");
        assert.equal(await button("Copy shared binding example").count(), 1);
        await main.getByText("Trace the copy with tracemem()", {exact: true}).click();
        await page.getByText("tracemem(x)", {exact: true}).waitFor();
        await link("Explore copy-on-modify").click();
        assert.equal(page.url(), url + "memory.html");
        await visit("Packages");
        assert.equal(page.url(), url + "packages.html");
        const suite = "https://github.com/t-kalinowski/r-source/blob/native-threads-" + version +
            "/tests/native-thread/";
        const study = suite + "compatibility/";
        assert.equal(await link("Test method").getAttribute("href"), study + "README.md");
        assert.equal(await link("Results by package").getAttribute("href"), study + "results.csv");
        assert.equal(await link("Worker counts").getAttribute("href"),
            suite + "evidence/runtime-redesign/package-workers.csv");
        assert.equal(await link("CPU measurements").getAttribute("href"),
            study + "README.md#did-the-workers-run-at-the-same-time");
        const packages = page.getByRole("combobox", { name: "Look up a package" });
        assert.equal(await packages.getByRole("option").count(), 200);
        const result = page.getByRole("region", { name: "Tested operation" });
        const cpu = result.getByText("CPU overlap", { exact: true });
        assert.equal(await packages.inputValue(), "vctrs");
        assert.match(await cpu.locator("..").innerText(), /CPU overlap \(earlier build c6c8fefdf3\)/);
        assert.match(await cpu.locator("..").innerText(), /Inconclusive at two workers\. Observed in 3 of 3 runs at five\./);
        await packages.selectOption("magrittr");
        assert.match(await cpu.locator("..").innerText(), /Repeat.*1 of 3.*five/);
        await packages.selectOption("numDeriv");
        assert.match(await cpu.locator("..").innerText(), /Observed in 3 of 3 runs at two workers and 3 of 3 at five\./);
        const both = /Matched at 2 and 5 workers/;
        for (const [name, call, worker, repeats] of [
            ["clipr", /clipr::clipr_available\(\)/, /no exclusive access/, both],
            ["withr", /withr::with_options/, /no exclusive access/, /digits option/],
            ["dplyr", /dplyr::summarise/, /exclusive access through completion/, /summarise contexts/],
            ["lubridate", /lubridate::ymd\("2024-02-29"\)/, /exclusive access through completion/, /LC_TIME/],
            ["renv", /renv::dependencies/, /exclusive access through completion/, /example.R/],
            ["vctrs", /vctrs::/, /resumed after 1 host call\./, both],
            ["bit64", /bit64::/, /resumed after 4 host calls\./, both],
            ["ggplot2", /p <- ggplot2::ggplot/, /exclusive access through completion/, both]
        ]) {
            await packages.selectOption(name);
            assert.match(await result.locator("pre").innerText(), call);
            assert.match(await result.getByText("Session", { exact: true }).locator("..").innerText(), /all four/);
            assert.match(await result.getByText("Worker", { exact: true }).locator("..").innerText(), worker);
            assert.match(await result.getByText("Repeated", { exact: true }).locator("..").innerText(), repeats);
        }
        assert.equal(await packages.locator("option:checked").innerText(), "ggplot2 4.0.5");
        assert.equal(await cpu.isVisible(), false);
        const examples = "https://github.com/t-kalinowski/r-source/blob/native-threads-" + version +
            "/tests/native-thread/integration/packages/README.md";
        assert.equal(await link("Native package examples").count(), 1);
        assert.equal(await link("Native package examples").getAttribute("href"), examples);
        const effects = "https://github.com/t-kalinowski/r-source/blob/native-threads-" + version +
            "/doc/native-thread-effects.md";
        assert.equal(await link("Shared state and C calls").getAttribute("href"), effects);
        await visit("Installation");
        assert.equal(page.url(), url + "install.html");
        await button("macOS").click();
        assert.equal(await page.getByLabel("Processor").inputValue(), "arm64");
        assert.equal(await link("Download r-threads-" + version + "-arm64.tar.gz").count(), 1);
        assert.equal(await button("Windows").count(), 1);
        await page.getByText("Use local files in Docker").click();
        await button("Copy Docker mount command").click();
        const mount = await clipboard();
        assert.ok(mount.includes('-v "${PWD}:/work:ro"'));
        assert.ok(mount.includes("-w /work r-threads:" + version));
        await button("Windows").click();
        assert.equal(await page.getByLabel("Processor").inputValue(), "amd64");
        assert.equal(await page.getByLabel("Processor").getByRole("option").count(), 1);
        await page.getByText(/PowerShell.*Linux containers/).waitFor();
        await button("Copy Docker mount command").click();
        assert.equal(await clipboard(), mount);
        assert.equal(mount.split("\n").length, 1);
        await button("Ubuntu 24.04").click();
        assert.equal(await button("Copy Docker mount command").count(), 0);
        await visit("Parallel maps");
        await link("Time these examples yourself").click();
        assert.equal(page.url(), url + "performance.html#timings");
        await link("Download compare.R").waitFor();
        const scaling = link("Download bootstrap-scaling.R");
        assert.equal(await scaling.count(), 1);
        const sizesDownload = page.waitForEvent("download");
        await scaling.click();
        const bySize = run(await readFile(await (await sizesDownload).path()));
        assert.match(bySize, /lapply\s+1\s+2\s+3\s+4\s+5\s*\n/);
        for (const sample of [272, 1088, 4352, 17408])
            assert.ok(bySize.includes("200 x " + sample + " "), sample);
        assert.ok(bySize.includes("2000 x 272 "));
        assert.ok(bySize.includes("One worker running lapply"));
        for (const width of [1440, 820, 390, 320]) {
            await page.setViewportSize({ width, height: 900 });
            await visit("Parallel maps");
            await baseline.click();
            const figure = page.getByRole("figure");
            assert.equal(await figure.locator("#reference:visible").innerText(),
                median(0, "pi_map").toFixed(1) + " ms");
            for (const [index, n] of widths.entries()) {
                await button(n).click();
                await figure.getByText("options(threads = " + n + "L)", { exact: true }).waitFor();
                const row = map.getByRole("row").nth(index + 2);
                assert.equal(await row.getByRole("button").getAttribute("aria-pressed"), "true");
                assert.deepEqual(await figure.locator("#duration:visible, #gain:visible").allTextContents(),
                    await row.getByRole("cell").allTextContents());
                if (median(Number(n), "pi_map") > median(0, "pi_map")) {
                    const color = el => getComputedStyle(el).color;
                    assert.equal(await figure.locator("#gain").evaluate(color),
                                 await row.getByRole("cell").last().evaluate(color));
                }
                const labels = await figure.locator("svg title").allTextContents();
                assert.deepEqual(labels.filter(x => x.startsWith("f(")).sort(),
                    Array.from({length: 60}, (_, i) => "f(" + (i + 1) + ")").sort());
            }
            assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
            await visit("Installation");
            await page.getByText("Install with rig", { exact: true }).click();
            for (const [platform, arch, format] of [
                ["Ubuntu 24.04", "amd64", "deb"], ["Ubuntu 24.04", "arm64", "deb"],
                ["macOS", "arm64", "tar.gz"], ["macOS", "amd64", "tar.gz"],
                ["Windows", "amd64", "tar.gz"],
                ["Other Linux", "amd64", "tar.gz"], ["Other Linux", "arm64", "tar.gz"]
            ]) {
                await button(platform).click();
                if (platform !== "Windows") await page.getByLabel("Processor").selectOption(arch);
                const file = "r-threads-" + version + "-" + arch + "." + format;
                const download = await link("Download " + file).getAttribute("href");
                assert.equal(download, release + "/" + file);
                const commands = await page.getByLabel("Terminal commands", { exact: true }).innerText();
                assert.ok(commands.includes(file));
                assert.ok(commands.includes(format === "deb" ?
                    "/opt/R/4.6.2-threads/bin/R --vanilla" : "docker run --rm -it r-threads:" + version));
                assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
                assert.deepEqual(await page.locator("pre").evaluateAll(lines =>
                    lines.filter(el => el.scrollWidth > el.clientWidth).map(el => el.innerText)), []);
            }
        }
        await button("Ubuntu 24.04").click();
        await page.getByText(/rig add .*r-threads-.*-amd64.deb/).waitFor();
        await visit("Performance");
        await button("Docker").click();
        await button("Copy timing command").click();
        assert.equal(await clipboard(),
            'docker run --rm -v "${PWD}:/work:ro" -w /work r-threads:' + version + ' Rscript --vanilla compare.R');
        for (const [topic, name, check] of [
            ["Background jobs", "Copy background example", "stopifnot(wait(job) == 1e6, sum(x) == 1000009)"],
            ["Parallel maps", "Copy map example", "stopifnot(identical(means, lapply(1:200, resample)))"],
            ["Background jobs", "Copy shared binding example", "stopifnot(identical(out$values$x, 1:4), identical(out$read(), 2:5))"]
        ]) {
            await visit(topic);
            await button(name).click();
            const code = await clipboard();
            run(code + "\n" + check + "\n");
        }
        await visit("Performance");
        const download = page.waitForEvent("download");
        await link("Download compare.R").click();
        const output = run(await readFile(await (await download).path()));
        const [elapsed, speedup] = output.split("Speedup vs lapply");
        assert.ok(speedup, "Report speedup as well as elapsed time");
        for (const table of [elapsed, speedup]) {
            assert.match(table, /lapply\s+1\s+2\s+3\s+4\s+5\s*\n/);
            for (const example of ["Pi with mtlapply", "Pi with futures", "Bootstrap",
                                   "Compiled loops", "Free variable", "Uneven work", "Small maps"]) {
                const row = table.split("\n").find(line => line.startsWith(example));
                assert.ok(row, example);
                const cells = row.slice(example.length).trim().split(/\s+/).map(Number);
                assert.equal(cells.length, 6);
                assert.ok(cells.every(Number.isFinite));
                if (table === speedup) assert.equal(cells[0], 1);
            }
        }
        await visit("Runtime design");
        await page.getByRole("heading", { name: "When does R look up x?" }).waitFor();
        assert.deepEqual(errors, []);
        console.log("Site navigation, search, installers, package data and timing scripts passed.");
    } finally {
        server.close();
        await browser.close();
    }
}
main().catch(error => { console.error(error); process.exitCode = 1; });
