"use strict";

const packages = get("package");
packages.onchange = () => {
    const {call, path, repeat, cpu} = packages.selectedOptions[0].dataset;
    get("operation").textContent = call;
    get("in-worker").textContent = "Matched stock R. " + path;
    get("repeated").textContent = repeat;
    get("cpu-result").hidden = !cpu;
    get("overlap").textContent = cpu;
};
packages.value = "vctrs";
packages.onchange();
