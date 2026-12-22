# In rank order. Each expression runs in its own vanilla session.
# Keep results free of timestamps, temporary paths and process-local references.
probes <- alist(
    rlang = rlang::as_label(rlang::expr(x + y)),
    ggplot2 = {
        p <- ggplot2::ggplot(data.frame(x = c(1, 1, 2)), ggplot2::aes(x)) +
            ggplot2::geom_bar()
        ggplot2::layer_data(p)[c("x", "count")]
    },
    cli = cli::ansi_strip("\033[31mred\033[0m"),
    lifecycle = lifecycle::badge("experimental"),
    vctrs = vctrs::vec_group_id(c("b", "a", "b", NA)),
    R6 = {
        counter <- R6::R6Class("Counter", public = list(n = 0L,
            bump = function() self$n <- self$n + 1L))$new()
        counter$bump()
        counter$n
    },
    Rcpp = .Call("rcpp_sum", c(1, 2, 3)),
    glue = as.character(glue::glue("sum = {1 + 2}")),
    withr = withr::with_options(list(digits = 4L), getOption("digits")),
    dplyr = dplyr::summarise(data.frame(g = c(1, 2, 1), x = 1:3), s = sum(x), .by = g),
    magrittr = magrittr::multiply_by(1:4, 3),
    fs = as.character(fs::path_file("some/folder/data.csv")),
    tibble = tibble::tibble(a = 1:3, b = 2 * a),
    jsonlite = jsonlite::fromJSON('{"name":"test","ids":[1,2,3]}'),
    RcppEigen = RcppEigen::fastLmPure(cbind(1, 1:5), c(1, 4, 6, 8, 10))$coefficients,
    cpp11 = .Call("cpp11_add", 20L),
    scales = scales::rescale(c(10, 20, 30)),
    S7 = {
        point <- S7::new_class("point", properties = list(x = S7::class_double))
        S7::prop(point(x = 3), "x")
    },
    pillar = format(pillar::pillar(1:3, title = "x")),
    bslib = bslib::theme_version(bslib::bs_theme(version = 5)),
    sass = as.character(sass::sass("p { width: 2px + 3px; }")),
    curl = curl::curl_escape("a b/c"),
    rmarkdown = {
        writeLines("# Title", "title.md")
        rmarkdown::pandoc_convert("title.md", from = "markdown", to = "html", output = "title.html")
        readLines("title.html")
    },
    gtable = {
        g <- gtable::gtable_matrix("cell", matrix(list(grid::rectGrob()), 1),
                                   grid::unit(1, "cm"), grid::unit(1, "cm"))
        g$layout
    },
    utf8 = utf8::utf8_width(c("a", "\u4e00")),
    isoband = isoband::isolines(c(1, 2), c(1, 2), matrix(c(1, 2, 3, 4), 2L), levels = 2.5),
    pkgconfig = {
        pkgconfig::set_config(study.answer = 42)
        pkgconfig::get_config("study.answer")
    },
    generics = generics::intersect(1:5, 3:7),
    viridisLite = viridisLite::viridis(4),
    farver = farver::decode_colour(c("#FF0000", "#00FF00")),
    RColorBrewer = RColorBrewer::brewer.pal(4, "Blues"),
    xfun = xfun::file_ext("report.Rmd"),
    purrr = purrr::map_dbl(1:4, function(x) x^2),
    otel = otel::as_attributes(list(n = 3, id = "test")),
    mime = mime::guess_type("plot.png"),
    labeling = labeling::extended(0, 17, 5),
    RcppParallel = RcppParallel::defaultNumThreads(),
    processx = processx::run("/bin/echo", "hello")$stdout,
    digest = digest::digest("abc", algo = "sha256", serialize = FALSE),
    stringi = stringi::stri_trans_nfc("cafe\u0301"),
    tidyr = tidyr::pivot_longer(data.frame(a = 1:2, b = 3:4), cols = c(a, b)),
    callr = callr::r(function() 6 * 7),
    knitr = knitr::knit(text = "Value: \x60r 6*7\x60", quiet = TRUE),
    stringr = stringr::str_extract_all("item1,item25", "[0-9]+"),
    htmltools = as.character(htmltools::tags$p("x < y")),
    tidyselect = tidyselect::eval_select(quote(starts_with("a")), data.frame(a = 1, b = 2)),
    base64enc = base64enc::base64encode(charToRaw("abc")),
    StanHeaders = .Call("stan_log1p_exp", 0),
    ps = ps::ps_pid(ps::ps_handle()) == Sys.getpid(),
    openssl = as.character(openssl::sha256(charToRaw("abc"))),
    fastmap = {
        m <- fastmap::fastmap()
        m$set("k", 42)
        m$get("k")
    },
    cachem = {
        m <- cachem::cache_mem()
        m$set("k", 42)
        m$get("k")
    },
    crayon = crayon::strip_style("\033[34mblue\033[0m"),
    rstan = {
        out <- rstan::stanc(model_name = "simple",
                            model_code = "parameters { real x; } model { x ~ normal(0, 1); }")
        stopifnot(out$status)
        out$model_name
    },
    rappdirs = basename(rappdirs::user_data_dir("demo")),
    tinytex = tinytex::is_tinytex(),
    fontawesome = as.character(fontawesome::fa("check")),
    yaml = yaml::yaml.load("a: [1, 2]"),
    shiny = {
        v <- shiny::reactiveVal(3)
        v(4)
        shiny::isolate(v())
    },
    evaluate = evaluate::evaluate("2 + 3")[[2]],
    backports = backports::import("backports", c("startsWith", "endsWith")),
    highr = highr::hi_html("x <- 3"),
    jquerylib = jquerylib::jquery_core()$version,
    readxl = readxl::read_excel(readxl::readxl_example("datasets.xlsx"), n_max = 3),
    memoise = {
        n <- 0L
        f <- memoise::memoise(function(x) {
            n <<- n + 1L
            x^2
        })
        c(f(3), f(3), n)
    },
    httr = httr::parse_url("https://example.org/data?q=42"),
    pkgbuild = pkgbuild::pkg_links_to_rcpp(find.package("RcppEigen")),
    numDeriv = numDeriv::grad(function(x) sum(x^2), c(2, 3)),
    desc = desc::desc_get("Package", file = system.file("DESCRIPTION", package = "desc")),
    gridExtra = gridExtra::tableGrob(data.frame(a = 1:2))$layout,
    tidyverse = tidyverse::tidyverse_packages(),
    abind = abind::abind(matrix(1:4, 2), matrix(5:8, 2), along = 3),
    data.table = {
        d <- data.table::data.table(g = c(1, 2, 1), x = 1:3)
        as.data.frame(d[, .(s = sum(x)), by = g])
    },
    pkgload = pkgload::parse_deps("utils, stats (>= 4.0)"),
    xml2 = xml2::xml_text(xml2::read_xml("<msg>hello</msg>")),
    BH = .Call("boost_factorial", 6L),
    zoo = zoo::rollmean(1:5, 3),
    hms = as.numeric(hms::as_hms("01:02:03")),
    checkmate = checkmate::test_integerish(c(1, 2, 3)),
    testthat = {
        testthat::expect_equal(1:3 + 1L, 2:4)
        TRUE
    },
    later = {
        n <- 0L
        later::later(function() n <<- 1L, delay = 0)
        later::run_now()
        n
    },
    textshaping = textshaping::shape_text("abc", family = "DejaVu Sans")$shape$index,
    htmlwidgets = htmlwidgets::createWidget("demo", list(n = 3))$x,
    readr = readr::read_csv(I("x,y\n1,2\n3,4"), show_col_types = FALSE)$x,
    systemfonts = basename(systemfonts::match_fonts("DejaVu Sans")$path),
    prettyunits = prettyunits::pretty_bytes(123456),
    RcppArmadillo = RcppArmadillo::fastLmPure(cbind(1, 1:5), c(1, 4, 6, 8, 10))$coefficients,
    matrixStats = matrixStats::rowMedians(matrix(1:12, 3)),
    lme4 = lme4::fixef(lme4::lmer(Reaction ~ Days + (1 | Subject), data = lme4::sleepstudy)),
    askpass = {
        options(askpass = function(prompt) toupper(prompt))
        askpass::askpass("demo")
    },
    rstudioapi = rstudioapi::isAvailable(),
    sys = sys::exec_internal("/bin/echo", "hello")$stdout,
    bit64 = as.character(bit64::as.integer64("9007199254740993") + 1L),
    rprojroot = {
        file.create("marker")
        rprojroot::find_root(rprojroot::has_file("marker")) == getwd()
    },
    promises = {
        answer <- NULL
        promises::then(promises::promise_resolve(42), function(x) answer <<- x)
        later::run_now()
        answer
    },
    httpuv = httpuv::encodeURI("a b"),
    progress = {
        bar <- progress::progress_bar$new(total = 2, clear = FALSE)
        bar$tick(2)
        bar$finished
    },
    ragg = {
        capture <- ragg::agg_capture(width = 8, height = 8, background = "red")
        pixels <- capture()
        grDevices::dev.off()
        pixels
    },
    vroom = vroom::vroom(I("x,y\n1,2\n3,4"), delim = ",", show_col_types = FALSE)$y + 1,
    bit = bit::as.which(bit::as.bit(c(TRUE, FALSE, TRUE))),
    DBI = as.character(DBI::dbQuoteIdentifier(DBI::ANSI(), 'a"b')),
    lubridate = as.character(lubridate::ymd("2024-02-29")),
    diffobj = as.character(diffobj::diffChr("abc", "abd", format = "raw")),
    commonmark = commonmark::markdown_html("**hello**"),
    tzdb = "Europe/Paris" %in% tzdb::tzdb_names(),
    xtable = print(xtable::xtable(data.frame(a = 1:2)), type = "html",
                   print.results = FALSE, comment = FALSE),
    timechange = as.character(timechange::time_add(as.Date("2020-01-31"), month = 1)),
    broom = broom::tidy(stats::lm(mpg ~ wt, data = mtcars)),
    car = car::vif(stats::lm(mpg ~ wt + hp, data = mtcars)),
    waldo = as.character(waldo::compare(1:3, 1:4)),
    sourcetools = sourcetools::tokenize_string("x <- 42"),
    clipr = clipr::clipr_available(),
    posterior = posterior::ess_bulk(matrix(1:40, ncol = 2)),
    distributional = mean(distributional::dist_normal(c(2, 3), 1)),
    plyr = plyr::count(c("a", "b", "a")),
    colorspace = colorspace::hex(colorspace::sRGB(1, 0, 0)),
    loo = loo::waic(matrix(-seq_len(40) / 100, ncol = 2))$estimates,
    brio = {
        brio::write_lines(c("a", "b"), "lines.txt")
        brio::read_lines("lines.txt")
    },
    lmtest = lmtest::coeftest(stats::lm(mpg ~ wt, data = mtcars)),
    igraph = igraph::distances(igraph::make_ring(5)),
    praise = {
        set.seed(42)
        praise::praise()
    },
    Rdpack = Rdpack::parse_1usage_text("mean(x, ...)"),
    reformulas = reformulas::findbars(y ~ x + (1 | g)),
    QuickJSR = QuickJSR::qjs_eval("6*7"),
    watcher = {
        tasks <- function() list.files("/proc/self/task")
        seen <- FALSE
        receive <- function(paths)
            if (any(startsWith(basename(paths), "marker"))) seen <<- TRUE
        w <- watcher::watcher(getwd(), callback = receive, latency = 0.01)
        # Initialize later's helper before identifying the monitor thread.
        later::later(function() NULL)
        later::run_now()
        before <- tasks()
        stopifnot(w$start(), w$is_running())
        monitor <- setdiff(tasks(), before)
        stopifnot(length(monitor) == 1L)
        # Only an observed event establishes readiness.
        while (!seen) {
            stopifnot(file.create(tempfile("marker")))
            later::run_now(timeoutSecs = 0.01)
        }
        stopifnot(w$stop(), !w$is_running())
        while (monitor %in% tasks()) {}
        seen
    },
    forecast = as.numeric(forecast::ses(1:12, h = 3, alpha = 0.4)$mean),
    reshape2 = reshape2::melt(matrix(1:4, 2)),
    cellranger = cellranger::as.cell_limits("A1:C3"),
    nloptr = nloptr::nloptr(0, function(x) (x - 3)^2,
        opts = list(algorithm = "NLOPT_LN_NELDERMEAD", xtol_rel = 1e-8))$solution,
    rematch = rematch::re_match("([0-9]+)", "a42"),
    rbibutils = rbibutils::charToBib("@misc{key, title={Demo}}")$title,
    haven = {
        haven::write_dta(data.frame(x = 1:3), "table.dta")
        x <- haven::read_dta("table.dta")$x
        list(values = as.numeric(x), metadata = S7::props(haven::meta(x)))
    },
    httr2 = httr2::url_parse("https://example.org/data?q=42"),
    lazyeval = lazyeval::interp(quote(x + 1), x = 3),
    openxlsx = {
        openxlsx::write.xlsx(data.frame(x = 1:3), "table.xlsx")
        openxlsx::read.xlsx("table.xlsx")
    },
    minqa = minqa::bobyqa(c(1, 1), function(x) sum((x - 2)^2))$par,
    inline = names(inline::getPlugin("Rcpp")),
    Formula = length(Formula::Formula(y ~ x | z)),
    quantreg = stats::coef(quantreg::rq(mpg ~ wt, data = mtcars)),
    MatrixModels = as.matrix(MatrixModels::model.Matrix(~ x, data = data.frame(x = 1:3))),
    ggrepel = {
        g <- ggrepel::geom_text_repel(ggplot2::aes(label = text), seed = 42)
        class(g$geom)
    },
    mvtnorm = mvtnorm::dmvnorm(c(0, 0)),
    markdown = markdown::markdownToHTML(text = "**hello**", fragment.only = TRUE),
    tensorA = tensorA::norm(tensorA::as.tensor(matrix(1:4, 2))),
    modelr = modelr::rmse(stats::lm(mpg ~ wt, data = mtcars), mtcars),
    crosstalk = crosstalk::SharedData$new(data.frame(x = 1:3), key = letters[1:3])$key(),
    cowplot = cowplot::get_legend(ggplot2::ggplot(mtcars, ggplot2::aes(wt, mpg,
        colour = factor(cyl))) + ggplot2::geom_point())$layout,
    gargle = gargle::field_mask(list(id = "x", nested = list(value = 1))),
    googledrive = as.character(googledrive::as_id("https://drive.google.com/file/d/abc123/view")),
    forcats = levels(forcats::fct_rev(factor(c("a", "b", "a")))),
    blob = blob::blob(charToRaw("abc"))[[1]],
    timeDate = as.character(timeDate::dayOfWeek(timeDate::timeDate("2024-02-29"))),
    googlesheets4 = as.character(googlesheets4::as_sheets_id("abc123")),
    urca = urca::ur.df(c(2, 4, 1, 5, 8, 2, 1, 3, 7, 6), lags = 1)@teststat,
    fracdiff = fracdiff::diffseries(1:8, d = 0.2),
    doBy = doBy::summaryBy(x ~ g, data.frame(g = c(1, 2, 1), x = 1:3), FUN = sum),
    quadprog = quadprog::solve.QP(diag(2), c(1, 2), diag(2))$solution,
    patchwork = class(patchwork::wrap_plots(ggplot2::ggplot(), ggplot2::ggplot())),
    dbplyr = as.character(dbplyr::translate_sql(mean(x, na.rm = TRUE),
                                               con = dbplyr::simulate_dbi())),
    pbkrtest = {
        model <- lme4::lmer(Reaction ~ Days + (1 | Subject), data = lme4::sleepstudy)
        as.matrix(pbkrtest::vcovAdj(model))
    },
    SparseM = as.matrix(SparseM::as.matrix.csr(diag(3))),
    zip = {
        writeLines("example", "data.txt")
        zip::zip("archive.zip", "data.txt")
        zip::zip_list("archive.zip")$filename
    },
    e1071 = e1071::skewness(c(1, 2, 5)),
    DT = DT::datatable(data.frame(x = 1:3), rownames = FALSE)$x$data$x,
    png = png::readPNG(png::writePNG(matrix(c(0, 1, 1, 0), 2), target = raw())),
    reprex = reprex::reprex_clean(input = c("1 + 1", "#> [1] 2"), wd = "."),
    sandwich = sandwich::vcovHC(stats::lm(mpg ~ wt, data = mtcars)),
    selectr = selectr::css_to_xpath("div > p.test"),
    uuid = uuid::UUIDparse("123e4567-e89b-12d3-a456-426614174000"),
    remotes = remotes::parse_repo_spec("example/demo@v1"),
    future = future::value(future::future(6 * 7)),
    proxy = as.numeric(proxy::dist(matrix(1:6, 2))),
    miniUI = as.character(miniUI::miniTitleBar("demo")),
    sf = {
        polygon <- sf::st_polygon(list(rbind(c(0, 0), c(2, 0), c(2, 2), c(0, 0))))
        as.numeric(sf::st_area(polygon))
    },
    rvest = rvest::html_text(rvest::html_element(rvest::read_html("<b>Hello</b>"), "b")),
    parallelly = parallelly::availableCores() > 0,
    foreach = foreach::"%do%"(foreach::foreach(i = 1:3, .combine = "c"), i * 2),
    litedown = litedown::mark(text = "**hello**"),
    renv = {
        writeLines("library(ggplot2)", "example.R")
        renv::dependencies("example.R", progress = FALSE)$Package
    },
    carData = dim(carData::Duncan),
    iterators = iterators::nextElem(iterators::iter(c("a", "b"))),
    Matrix = as.matrix(crossprod(Matrix::Matrix(diag(3), sparse = TRUE))),
    Deriv = Deriv::Deriv(quote(x^3 + 2*x), "x"),
    globals = globals::findGlobals(quote(x + y)),
    BiocManager = BiocManager::repositories(version = "3.24")[["BioCsoft"]],
    writexl = {
        writexl::write_xlsx(data.frame(x = 1:3), "table.xlsx")
        readxl::read_excel("table.xlsx")$x
    },
    conflicted = names(conflicted::conflict_scout(c("dplyr", "stats"))),
    V8 = V8::v8()$eval("6*7"),
    ggridges = class(ggridges::geom_ridgeline()$geom),
    listenv = {
        x <- listenv::listenv(a = 1, b = 2)
        x$c <- 3
        as.list(x)
    },
    pak = "rlang" %in% pak::pkg_list(lib = .libPaths()[1])$package,
    coda = coda::effectiveSize(coda::mcmc(1:30)),
    dtplyr = {
        d <- dtplyr::lazy_dt(data.frame(x = 1:3))
        as.data.frame(dplyr::mutate(d, y = 2 * x))
    },
    roxygen2 = roxygen2::parse_text(c("#' A title", "f <- function(x) x"))[[1]]$tags[[1]]$val,
    devtools = devtools::as.package(find.package("devtools"))$package,
    xts = as.numeric(xts::xts(1:3, as.Date("2020-01-01") + 1:3)[2]),
    gtools = gtools::permutations(3, 2),
    psych = psych::describe(c(1, 2, 4, 8))[, c("mean", "sd")],
    bitops = bitops::bitXor(1:3, 3L),
    rematch2 = rematch2::re_match("a42", "([0-9]+)")
)
