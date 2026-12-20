(() => {
  "use strict";

  const STAGES = [
    {
      short: "Fetch",
      title: "Fetching the page",
      detail: "Getting the full article from the site.",
    },
    {
      short: "Clean",
      title: "Cleaning the article",
      detail: "Extracting the article and building the spoken plan.",
    },
    {
      short: "Ready",
      title: "Ready to read",
      detail: "Opening the reader.",
    },
  ];

  const NOTE = "Large pages can take a few seconds.";
  const LONG = "Still working on this page.";
  const LONG_NOTE = "You can keep waiting, or cancel and try another link.";
  const MAX_TIME = 7.8;
  const SHOW_AT = 0.3;
  const EXPAND_AT = 2.0;
  const LONG_AT = 5.0;
  const READY_AT = 6.4;

  const params = new URLSearchParams(window.location.search);
  const scrub = document.getElementById("scrub");
  const clock = document.getElementById("clock");
  const playButton = document.getElementById("play");
  const reduce = document.getElementById("reduce");
  const cancelNote = document.getElementById("cancel-note");

  const solo = params.get("solo");
  if (solo) {
    document.body.classList.add("solo");
    document.body.dataset.solo = solo;
  }

  const motionQuery = window.matchMedia("(prefers-reduced-motion: reduce)");
  reduce.checked = params.has("reduce")
    ? params.get("reduce") === "1"
    : motionQuery.matches;

  let reduceMotion = reduce.checked;
  let time = params.has("t") ? Number(params.get("t")) : 5.6;
  if (!Number.isFinite(time)) time = 5.6;
  time = Math.max(0, Math.min(MAX_TIME, time));

  let playing = false;
  let rafId = null;
  let lastTimestamp = 0;
  let focusTimer = null;
  let primed = false;

  const swapEase = () => {
    const value = getComputedStyle(document.documentElement)
      .getPropertyValue("--motion-screen-ease")
      .trim();
    return value || "ease";
  };

  function setText(el, text, animate) {
    if (!el || el.textContent === text) return;
    el.textContent = text;
    if (animate && primed && !reduceMotion && el.animate) {
      el.animate([{ opacity: 0 }, { opacity: 1 }], {
        duration: 180,
        easing: swapEase(),
      });
    }
  }

  function setRowStates(container, stage, ready) {
    container.querySelectorAll(".stage-row").forEach((row) => {
      const index = Number(row.dataset.row);
      row.classList.toggle("is-done", ready || index < stage);
      row.classList.toggle("is-active", !ready && index === stage);
    });
  }

  function render() {
    const t = time;
    const visible = t >= SHOW_AT;
    const stage = t < EXPAND_AT ? 0 : t < READY_AT ? 1 : 2;
    const ready = stage === 2;
    const long = t >= LONG_AT && !ready;
    const timerText = t >= EXPAND_AT && !ready ? `${t.toFixed(1)} s` : "";
    const current = STAGES[stage];

    document.querySelectorAll(".loadline").forEach((loadline) => {
      loadline.dataset.visible = String(visible);
    });

    /* Quiet Rail */
    const railStatus = document.querySelector(".rail-status");
    const railTime = document.querySelector(".rail-time");
    setText(railStatus, long ? LONG : current.title);
    setText(railTime, timerText);
    document
      .querySelectorAll(".rail-seg")
      .forEach((seg) => {
        const index = Number(seg.dataset.seg);
        seg.classList.toggle("is-done", ready || index < stage);
        seg.classList.toggle("is-active", !ready && index === stage);
      });
    document.querySelectorAll(".rail-labels span").forEach((label) => {
      const index = Number(label.dataset.label);
      label.classList.toggle("is-done", ready || index < stage);
      label.classList.toggle("is-active", !ready && index === stage);
    });
    document
      .querySelectorAll('[data-variant="rail"] .cancel')
      .forEach((button) => {
        button.hidden = !long;
      });

    /* Progressive Dock */
    const dock = document.querySelector(".dock");
    dock.dataset.expanded = String(t >= EXPAND_AT);
    document.querySelectorAll(".dock-dot").forEach((dot) => {
      const index = Number(dot.dataset.dot);
      dot.classList.toggle("is-done", ready || index < stage);
      dot.classList.toggle("is-active", !ready && index === stage);
    });
    const compactLabel = document.querySelector(".dock-compact-label");
    setText(compactLabel, current.title);
    compactLabel.classList.toggle("is-active", !ready);
    const dockFull = document.querySelector(".dock-full");
    setRowStates(dockFull, stage, ready);
    setText(dockFull.querySelector(".dock-detail"), current.detail);
    setText(dockFull.querySelector(".dock-time"), timerText);
    const dockNote = dockFull.querySelector(".dock-note");
    setText(dockNote, t >= EXPAND_AT && !ready ? (long ? LONG_NOTE : NOTE) : "");
    const dockLate = dockFull.querySelector(".dock-late");
    dockLate.hidden = !long;
    dockFull.querySelector(".cancel").hidden = !long;

    /* Headline Card */
    const hc = document.querySelector(".headline-card");
    setText(
      hc.querySelector(".hc-title"),
      long ? LONG : current.title,
      true
    );
    setText(hc.querySelector(".hc-detail"), current.detail, true);
    setText(
      hc.querySelector(".hc-note"),
      t >= EXPAND_AT && !ready ? (long ? LONG_NOTE : NOTE) : ""
    );
    setText(hc.querySelector(".hc-time"), timerText);
    hc.querySelectorAll(".hc-seg").forEach((seg) => {
      const index = Number(seg.dataset.hcSeg);
      seg.classList.toggle("is-done", ready || index < stage);
      seg.classList.toggle("is-active", !ready && index === stage);
    });
    hc.querySelector(".hc-late").hidden = !long;
    hc.querySelector(".cancel").hidden = !long;

    /* Preparation Receipt */
    const receipt = document.querySelector(".receipt-card");
    setRowStates(receipt, stage, ready);
    setText(receipt.querySelector(".receipt-detail"), current.detail, true);
    setText(receipt.querySelector(".receipt-time"), timerText);
    const receiptFoot = receipt.querySelector(".receipt-foot");
    const receiptMessage = receipt.querySelector(".receipt-message");
    const footMessage = long
      ? LONG
      : t >= EXPAND_AT && !ready
      ? NOTE
      : "";
    setText(receiptMessage, footMessage);
    receiptFoot.hidden = footMessage === "" && !long;
    receipt.querySelector(".cancel").hidden = !long;

    clock.textContent = `${t.toFixed(1)} s`;
    if (document.activeElement !== scrub || playing) {
      scrub.value = String(t);
    }
  }

  function setTime(next) {
    time = Math.max(0, Math.min(MAX_TIME, next));
    render();
  }

  function stopPlay() {
    playing = false;
    if (rafId !== null) cancelAnimationFrame(rafId);
    rafId = null;
    lastTimestamp = 0;
    playButton.textContent = "Play timeline";
  }

  function tick(timestamp) {
    if (!playing) return;
    if (!lastTimestamp) lastTimestamp = timestamp;
    const delta = (timestamp - lastTimestamp) / 1000;
    lastTimestamp = timestamp;
    time += delta;
    if (time >= MAX_TIME) {
      setTime(MAX_TIME);
      stopPlay();
      return;
    }
    render();
    rafId = requestAnimationFrame(tick);
  }

  playButton.addEventListener("click", () => {
    cancelNote.textContent = "";
    if (playing) {
      stopPlay();
      return;
    }
    if (time >= MAX_TIME - 0.05) setTime(0);
    playing = true;
    lastTimestamp = 0;
    playButton.textContent = "Pause timeline";
    rafId = requestAnimationFrame(tick);
  });

  scrub.addEventListener("input", () => {
    cancelNote.textContent = "";
    stopPlay();
    setTime(Number(scrub.value));
  });

  reduce.addEventListener("change", () => {
    reduceMotion = reduce.checked;
    document.body.classList.toggle("reduce-motion", reduceMotion);
    render();
  });

  document.querySelectorAll(".cancel").forEach((button) => {
    button.addEventListener("click", () => {
      stopPlay();
      setTime(0);
      cancelNote.textContent = "Canceled — back to the editable link field.";
      document.querySelectorAll(".mock-field").forEach((field) => {
        field.classList.add("is-focused");
      });
      if (focusTimer) clearTimeout(focusTimer);
      focusTimer = setTimeout(() => {
        document.querySelectorAll(".mock-field").forEach((field) => {
          field.classList.remove("is-focused");
        });
      }, 1600);
    });
  });

  document.body.classList.toggle("reduce-motion", reduceMotion);
  render();
  primed = true;
})();
