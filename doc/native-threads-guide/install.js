"use strict";

const release = get("release").href;
const version = get("release").dataset.version;
const processor = get("processor");
const workdir = '-v "${PWD}:/work:ro" -w /work r-threads:' + version;
get("mount-command").textContent = "docker run --rm -it " + workdir;
const instructions = {
    "Ubuntu 24.04": "In the download directory, install alongside your usual R and start a clean session.",
    "macOS": "Start Docker Desktop. In Terminal, run these commands in the download folder to open a Linux R console.",
    "Windows": "Open PowerShell in the download folder. Start Docker Desktop with Linux containers, then run these commands.",
    "Other Linux": "Start Docker, then run these commands in the download directory to open an R console."
};
function installer() {
    const platform = get("platform").querySelector('[aria-pressed="true"]').textContent;
    const ubuntu = platform === "Ubuntu 24.04";
    const file = `r-threads-${version}-${processor.value}.${ubuntu ? "deb" : "tar.gz"}`;
    const url = release.replace("/tag/", "/download/") + "/" + file;
    get("download").href = url;
    get("filename").textContent = "Download " + file;
    get("instructions").textContent = instructions[platform];
    get("commands").textContent = ubuntu ?
        `sudo apt install ./${file}\n/opt/R/4.6.2-threads/bin/R --vanilla` :
        `docker load -i ${file}\ndocker run --rm -it r-threads:${version}`;
    get("rig").hidden = !ubuntu;
    get("mount").hidden = ubuntu;
    get("rig-commands").textContent = `sudo rig add --without-pak ${url}\nR-4.6.2-threads --vanilla`;
    get("remove").textContent = ubuntu ?
        "Quit R with q(). Run sudo apt remove r-4.6.2-threads or, if you used rig, sudo rig rm 4.6.2-threads." :
        `Quit with q(). Docker removes the container and its files on exit. To delete the image, run docker image rm r-threads:${version}.`;
}

choices("#platform button", platform => {
    const options = platform === "macOS" ?
        [["Apple silicon", "arm64"], ["Intel Mac", "amd64"]] :
        platform === "Windows" ? [["Intel / AMD x64", "amd64"]] :
        [["Intel / AMD", "amd64"], ["ARM64", "arm64"]];
    processor.replaceChildren(...options.map(([label, arch]) => new Option(label, arch)));
    processor.disabled = options.length === 1;
    installer();
});
processor.onchange = installer;
