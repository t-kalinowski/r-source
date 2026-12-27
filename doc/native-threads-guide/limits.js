"use strict";

const data = JSON.parse(get("measurements").textContent);
get("package-jobs").innerHTML = Object.entries(data.packages).map(([width, v]) =>
    '<tr><th scope="row">' + width + '</th><td>' + v.jobs + '</td><td>' + v.no_pause +
    '</td><td>' + v.resumed + '</td><td>' + v.promoted + '</td></tr>').join("");
