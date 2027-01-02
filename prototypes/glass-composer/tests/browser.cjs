// Optional browser proof. Supply Playwright on NODE_PATH and install Chrome. No server or network needed.
const { chromium } = require("playwright");
const { resolve } = require("node:path");
const { pathToFileURL } = require("node:url");
const assert = require("node:assert/strict");
const root = resolve(__dirname, "../../../build/glass-composer");
const url = name => pathToFileURL(resolve(root, name+".html")).href;

async function check(browser, gpu) {
  const context = await browser.newContext({ offline:true, viewport:{ width:780, height:634 }, colorScheme:"light" });
  if (!gpu) await context.addInitScript(() => Object.defineProperty(navigator, "gpu", { value:undefined }));
  const page = await context.newPage(), errors = [];
  page.setDefaultTimeout(5000);
  page.on("pageerror", error => errors.push(error.message));
  page.on("console", m => { if (m.type()==="error") errors.push(m.text()); });
  page.on("request", r => { if (r.url().startsWith("http")) errors.push("Unexpected network request"); });
  const $ = id => page.locator("#"+id);
  const click = name => page.getByRole("button", { name, exact:true }).click();
  const pick = name => page.getByRole("menu").getByRole(/^(GPT|Medium)/.test(name) ? "menuitemradio" : "menuitem", { name, exact:true }).click();
  const idle = () => page.waitForFunction(() => typeof frame !== "undefined" && frame && !raf && !frame.moving &&
    Math.abs(frame.surface.w - document.getElementById("draft-area").getBoundingClientRect().width)<.1);
  const shot = async name => { await idle(); if (gpu) await page.screenshot({path:resolve(root, name+".png")}); };
  const editor = $("text");
  await page.goto(url(gpu ? "Composer" : "Inline"));
  await idle();
  if (gpu) await page.waitForSelector("[data-gpu]");
  assert.match(await $("renderer").textContent(), gpu ? /WebGPU/ : /Canvas/);
  await shot("Browser");
  await click("Adaptive");
  await idle();
  const pill = await $("composer").boundingBox();
  assert.equal(pill.height, 48);
  assert.ok(await $("agent").isHidden());
  const draft = "Can we give the sky a little more room?";
  await editor.fill(draft);
  await idle();
  assert.ok(await $("agent").isVisible());
  const card = await $("composer").boundingBox();
  assert.equal(card.y+card.height, pill.y+pill.height);
  await editor.press("Shift+Enter");
  await editor.pressSequentially("Keep the lighthouse in focus.");
  await $("agent").click();
  await pick("GPT-6.3");
  await $("effort").click();
  await pick("Medium");
  const before = await editor.inputValue();
  assert.match(before,/\nKeep/);
  await click("Replay growth (R)");
  await editor.focus();
  assert.equal(await editor.inputValue(), before);
  await page.keyboard.press("Alt+Enter");
  await idle();
  assert.equal(await editor.inputValue(),"");
  assert.match(await $("edit").textContent(),/lighthouse/);
  await $("add").click();
  await pick("Attach this print");
  await click("Preview Headlands.jpg");
  await page.locator("#viewer img").evaluate(img=>img.decode());
  await page.keyboard.press("Escape");
  await $("queue").click();
  await idle();
  await $("next").click();
  assert.match(await $("edit").textContent(), /Headlands/);
  await $("edit").click();
  await idle();
  assert.equal(await editor.inputValue(), "");
  assert.ok(await $("send").isEnabled());
  await editor.fill("Use this palette.");
  await shot("BrowserStack");
  await $("edit").click();
  await idle();
  assert.equal(await editor.inputValue(), before);
  assert.equal(await $("agent").textContent(), "GPT-6.3");
  assert.equal(await $("effort").textContent(), "Medium");
  await $("now").click();
  await idle();
  assert.equal(await editor.inputValue(), before);
  await page.locator("#messages .mine button.file").click();
  await click("Close preview");
  await editor.press("Enter");
  await idle();
  assert.equal(await editor.inputValue(), "");
  assert.equal(await page.locator("#messages .meta").count(), 2);
  await click("Stop response");
  await $("scene").click();

  // Exercise the real file input, then a browser drop and paste. File bytes stay with the host.
  const picker = page.waitForEvent("filechooser");
  await $("add").click(); await pick("Attach files…");
  await (await picker).setFiles({ name:"印刷.txt", mimeType:"text/plain", buffer:Buffer.from("<a>vermillion</a>") });
  await click("Preview 印刷.txt");
  await page.locator("#viewer pre").filter({hasText:"vermillion"}).waitFor();
  assert.equal(await $("viewer").innerText(), "<a>vermillion</a>");
  assert.equal(await page.locator("#viewer a").count(), 0);
  await click("Close preview");
  await page.evaluate(()=>{
    const file = new DataTransfer();
    for (const name of ["tide.txt","coast.txt","lake.txt","sky.txt"]) file.items.add(new File([name],name,{type:"text/plain"}));
    for (const type of ["dragover","drop"]) {
      const event = new DragEvent(type,{dataTransfer:file,bubbles:true,cancelable:true});
      if (document.querySelector("#text").dispatchEvent(event)) throw Error("Browser default wasn't prevented");
    }
    const paste = new DataTransfer();
    paste.items.add(new File(["ocean"],"sea.txt",{type:"text/plain"}));
    document.querySelector("#text").dispatchEvent(new ClipboardEvent("paste",{clipboardData:paste,bubbles:true,cancelable:true}));
  });
  await idle();
  assert.equal(await $("more").textContent(), "+2");
  await page.setViewportSize({width:342,height:629});
  await idle();
  assert.equal(await $("more").textContent(), "+5");
  await $("more").click();
  assert.equal(await page.locator("#viewer .entry").count(), 6);
  await page.locator("#viewer").getByRole("button",{name:"Remove sea.txt"}).click();
  assert.equal(await page.locator("#viewer .entry").count(), 5);
  await page.locator("#viewer").getByRole("button",{name:"Preview sky.txt"}).click();
  await page.getByText("sky.txt",{exact:true}).last().waitFor();
  await click("Close preview");
  await $("send").click(); await idle();
  assert.equal(await page.locator("#messages button.file").count(),6);
  await $("scene").click();
  await click("Pill");
  await editor.fill("A\nB\nC\nD\nE\nF\nG\nH\n");
  await idle();
  assert.ok(await editor.evaluate(el=>el.scrollHeight > el.clientHeight));
  await editor.fill("");
  await idle();
  assert.equal((await $("composer").boundingBox()).height,48);
  await $("night").click();
  await shot("BrowserPhone");
  await $("settings").click();
  await $("radius").fill("25");
  await $("accent").selectOption({label:"Ocean"});
  await $("copy").click();
  await page.waitForFunction(()=>document.getElementById("copy").textContent==="Copied" || !document.getElementById("source").hidden);
  await $("reset").click();
  assert.equal(await $("radius").inputValue(),"22");
  await page.keyboard.press("Escape");
  await page.emulateMedia({reducedMotion:"reduce"});
  await page.keyboard.press("3");
  await editor.fill("Hey");
  await idle();
  assert.ok(await $("agent").isVisible());
  await editor.press("2");
  assert.ok(await $("agent").isVisible());
  await page.setViewportSize({width:320,height:225});
  await idle();
  assert.ok((await $("composer").boundingBox()).y>=0);
  await $("add").click();
  await page.getByText("Attach files…",{exact:true}).waitFor();
  await page.keyboard.press("Escape");
  assert.deepEqual(errors, []);
  if (gpu) assert.ok(await $("metal").isVisible());
  await context.close();
  console.log("Passed editor, motion, menus, queue, picker, drop, paste, previews, overflow, copy and resizing on",gpu?"WebGPU":"Canvas");
}

// Presses, menus, names and springs, with a mouse and then with keys.
async function feel(browser, gpu) {
  const page = await browser.newPage({ offline:true, viewport:{ width:780, height:634 }, colorScheme:"light" }), errors = [];
  page.setDefaultTimeout(5000);
  page.on("pageerror", error => errors.push(error.message));
  const $ = id => page.locator("#"+id), { mouse, keyboard } = page;
  const drawn = () => page.evaluate(() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))));
  const idle = async () => { await drawn(); await page.waitForFunction(() => frame && !raf && !frame.moving); };
  const spot = async el => { const b = await el.boundingBox(); return [b.x+b.width/2, b.y+b.height/2]; };
  const over = async el => mouse.move(...await spot(el), { steps:2 });
  const focus = () => page.evaluate(() => document.activeElement.textContent.trim() || document.activeElement.id);
  const option = name => $("menu").getByText(name, { exact:true });
  const height = () => page.evaluate(() => frame.surface.h);
  const away = () => mouse.move(390, 300);
  await page.goto(url("Composer")+(gpu ? "" : "?canvas"));
  await page.waitForFunction(gpu => typeof frame !== "undefined" && frame && !!window.document.querySelector("[data-gpu]") === gpu, gpu);
  await idle();
  assert.equal(await page.locator("[title]").count(), 0);

  // Press, drag and release picks. The opening press alone keeps the menu open and a release elsewhere closes it.
  await over($("add"));await mouse.down();
  assert.ok(await $("menu").isVisible());
  assert.equal(await page.evaluate(() => document.activeElement.id), "menu");
  await mouse.up();
  assert.ok(await $("menu").isVisible());
  await over($("add"));await mouse.down();await mouse.up();
  await $("menu").waitFor({ state:"hidden" });
  await mouse.down();await over(option("Queue an example"));
  assert.equal(await focus(), "Queue an example");
  assert.equal(await page.evaluate(() => getComputedStyle(document.activeElement).outlineStyle), "none");
  await mouse.up();await $("menu").waitFor({ state:"hidden" });await idle();
  assert.match(await $("edit").textContent(), /square crop/);
  await over($("add"));await mouse.down();await away();await mouse.up();
  await $("menu").waitFor({ state:"hidden" });
  assert.equal(await page.evaluate(() => state.count), 1);

  // A press that slides off does nothing and lets go. Sliding back presses again.
  const scale = el => el.evaluate(async el => { await Promise.all(el.getAnimations().map(a => a.finished)); return new DOMMatrix(getComputedStyle(el).transform).a.toFixed(2); });
  await over($("remove"));await mouse.down();assert.equal(await scale($("remove")), "0.97");
  await away();assert.equal(await scale($("remove")), "1.00");
  await over($("remove"));assert.equal(await scale($("remove")), "0.97");
  await away();await mouse.up();
  assert.equal(await page.evaluate(() => state.count), 1);
  await $("remove").click();await idle();
  assert.ok(await $("top").isHidden());

  // The first name waits. Its neighbors follow at once. A press takes it away.
  await away();await page.waitForTimeout(350);
  await over($("scene"));await page.waitForTimeout(250);assert.ok(await $("tip").isHidden());
  await $("tip").waitFor();assert.equal(await $("tip").textContent(), "Show conversation");
  await over($("night"));assert.equal(await $("tip").textContent(), "Dark glass");
  await over($("settings"));assert.ok(await $("tip").isVisible());
  await mouse.down();assert.ok(await $("tip").isHidden());await mouse.up();
  await keyboard.press("Escape");await away();

  // A layout glides under the mouse, turns around midway and lands at once under a key.
  const pill = await height();
  await page.evaluate(() => { $("speed").value = ".25"; });
  await page.getByRole("button", { name:"Pi Desk" }).click();
  await page.waitForFunction(h => frame.moving && frame.surface.h > h+4, pill);
  const jump = await page.evaluate(() => { const before = frame.surface.h; setActive(1); return new Promise(r => requestAnimationFrame(() => r(Math.abs(frame.surface.h-before)))); });
  assert.ok(jump < 6, "a reversal jumped "+jump);
  await idle();assert.equal(await height(), pill);
  await keyboard.press("1");await drawn();
  assert.ok(await page.evaluate(() => !frame.moving));
  assert.ok(await height() > pill);
  assert.equal(await page.evaluate(() => picker.querySelector(".proto-picker-highlight").getAnimations().length), 0);
  await keyboard.press("2");await drawn();assert.equal(await height(), pill);

  // A send from the keyboard lands at once too.
  await $("text").fill("One\nTwo\nThree");await idle();
  const tall = await height();assert.ok(tall > pill);
  await $("text").press("Alt+Enter");await drawn();
  assert.ok(await page.evaluate(() => !frame.moving && state.count === 1));
  await page.evaluate(() => { keys = true; action("remove"); $("speed").value = "1"; });await idle();

  // Keys open a menu at the current choice, without a fade. Home, End, letters, wrapping, Tab and Escape.
  await $("text").fill("");await page.evaluate(() => setActive(0));await idle();
  await $("agent").focus();await keyboard.press("Enter");
  assert.equal(await focus(), "Opus 5.6");
  assert.equal(await $("menu").evaluate(el => el.getAnimations().length), 0);
  assert.equal(await page.locator("#menu [role=menuitemradio][aria-checked=true]").count(), 1);
  await keyboard.press("End");assert.equal(await focus(), "Auto");
  await keyboard.press("ArrowDown");assert.equal(await focus(), "Opus 5.6");
  await keyboard.press("ArrowUp");assert.equal(await focus(), "Auto");
  await keyboard.press("Home");await keyboard.press("s");assert.equal(await focus(), "Sonnet 5.6");
  await keyboard.press("Tab");assert.ok(await $("menu").isHidden());
  assert.equal(await page.evaluate(() => document.activeElement.id), "agent");
  await keyboard.press("Space");await keyboard.press("g");await keyboard.press("Enter");
  assert.equal(await $("agent").textContent(), "GPT-6.3");
  await $("add").focus();assert.equal(await $("tip").textContent(), "Add files or insert an example");
  await keyboard.press("Enter");await keyboard.press("a");
  assert.equal(await focus(), "Attach this print");
  await keyboard.press("a");assert.equal(await focus(), "Attach files…");
  await keyboard.press("Escape");assert.ok(await $("menu").isHidden());

  // An opening menu turns around from where it is.
  await page.evaluate(() => { document.documentElement.appendChild(Object.assign(document.createElement("style"), { textContent:"#menu{transition-duration:1s!important}" })); });
  await over($("effort"));await mouse.down();await mouse.up();await page.waitForTimeout(120);
  const shown = await $("menu").evaluate(el => +getComputedStyle(el).opacity);
  await mouse.down();await mouse.up();
  const turned = await $("menu").evaluate(el => +getComputedStyle(el).opacity);
  assert.ok(shown > 0 && shown < 1 && Math.abs(turned-shown) < .25, [shown,turned].join(" → "));
  await $("menu").waitFor({ state:"hidden" });

  // One selection for the pointer and the arrow keys.
  await $("text").fill("/");
  await over($("choices").getByText("/outline"));
  const chosen = () => page.locator("#choices [aria-selected=true]").allTextContents();
  assert.deepEqual(await chosen(), ["/outline"]);
  await $("text").press("ArrowUp");assert.deepEqual(await chosen(), ["/rewrite"]);
  const lit = await page.locator("#choices button").evaluateAll(all => all.filter(el => getComputedStyle(el).backgroundColor !== "rgba(0, 0, 0, 0)").length);
  assert.equal(lit, 1);
  await $("choices").getByText("/rewrite").click();
  assert.equal(await $("text").inputValue(), "/rewrite ");
  const weights = await page.evaluate(() => [...document.querySelectorAll(".proto-picker-item")].map(el => getComputedStyle(el).fontWeight));
  assert.equal(new Set(weights).size, 1);

  // Touch opens a menu on click, so a scroll that starts on it stays a scroll.
  await page.evaluate(() => { hideMenu(); $("add").dispatchEvent(new PointerEvent("pointerdown", { pointerType:"touch", bubbles:true })); });
  assert.ok(await page.evaluate(() => menu.hidden));
  assert.deepEqual(errors, []);
  await page.close();
  console.log("Passed press, drag and release, slide off, names, reversal, menu keys and one selection on", gpu ? "WebGPU" : "Canvas");
}

// Add WebGPU or Canvas to run one renderer.
(async()=>{
  const browser = await chromium.launch({channel:"chrome",headless:true});
  const gpus = process.argv[2] ? [process.argv[2] === "WebGPU"] : [true,false];
  try { await Promise.all(gpus.flatMap(gpu => [check(browser,gpu), feel(browser,gpu)])); }
  finally { await browser.close(); }
})().catch(error=>{console.error(error); process.exitCode=1;});
