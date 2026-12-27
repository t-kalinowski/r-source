"use strict";

const get = id => document.getElementById(id);

function choices(selector, select) {
    const buttons = [...document.querySelectorAll(selector)];
    for (const button of buttons) {
        button.onclick = () => {
            for (const other of buttons) {
                other.setAttribute("aria-pressed", other.textContent === button.textContent);
            }
            select(button.textContent);
        };
    }
    buttons.find(b => b.getAttribute("aria-pressed") === "true").click();
}

// A lab can have several controls that update the same diagram.
const state = {};
function lab(render) {
    for (const group of document.querySelectorAll("[data-controls]")) {
        const key = group.dataset.controls;
        state[key] = group.querySelector("[aria-pressed=true]").dataset.value;
        group.addEventListener("click", event => {
            const choice = event.target.closest("button");
            if (!choice) return;
            state[key] = choice.dataset.value;
            for (const button of group.querySelectorAll("button"))
                button.setAttribute("aria-pressed", String(button === choice));
            render[key]();
        });
    }
    for (const draw of new Set(Object.values(render))) draw();
}

const escape = text => text.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;");

function code(id, lines, current) {
    const pre = get(id);
    pre.innerHTML = "";
    for (const [step, text] of lines) {
        const line = document.createElement("span");
        line.className = step === current ? "line current" : "line";
        const highlighted = escape(text)
            .replace(/\b([A-Za-z_.]+)(?=\()/g, '<span class="fn">$1</span>')
            .replace(/\b(\d+(?:e\d+)?L?|TRUE|FALSE)\b/g, '<span class="literal">$1</span>');
        line.innerHTML = text.startsWith("#") ? '<span class="comment">' + highlighted + '</span>' : highlighted;
        pre.append(line);
    }
}

for (const button of document.querySelectorAll("[data-copy], .snippet button")) {
    const label = button.textContent;
    button.addEventListener("click", async () => {
        const text = button.dataset.copy ?
            Array.from(get(button.dataset.copy).children, line => line.textContent).join("\n") :
            button.closest(".snippet").querySelector("code").innerText;
        await navigator.clipboard.writeText(text);
        button.textContent = "Copied";
        setTimeout(() => { button.textContent = label; }, 1800);
    });
}
