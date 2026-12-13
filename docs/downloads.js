"use strict";

const repository = "https://github.com/byMarcelin/nearwire";
const releases = `${repository}/releases`;
const cards = [...document.querySelectorAll("[data-platform]")];
const primary = document.querySelector("#recommended");
const note = document.querySelector("#download-note");
const releaseNote = document.querySelector("#release-note");

function detectPlatform(userAgent, platform) {
  const reported = platform.toLowerCase();
  const agent = userAgent.toLowerCase();
  if (agent.includes("android") || reported === "android") return "android";
  if (reported.startsWith("win") || agent.includes("windows nt")) return "windows";
  if ((reported.startsWith("linux") || agent.includes("linux")) &&
      !agent.includes("cros") && !agent.includes("mobile")) return "linux";
  return null;
}

const device = detectPlatform(navigator.userAgent,
  navigator.userAgentData?.platform || navigator.platform || "");
const chosen = cards.find(card => card.dataset.platform === device);
const deviceName = chosen?.querySelector("h3").textContent;

if (chosen) {
  chosen.classList.add("recommended");
  chosen.querySelector("h3").insertAdjacentText("afterend", " · Your platform");
  primary.textContent = `Download for ${deviceName}`;
  primary.href = chosen.querySelector("a").href;
  note.textContent = `${deviceName} detected`;
} else {
  primary.href = "#download";
  primary.textContent = "Choose your platform";
}

async function showRelease() {
  try {
    const response = await fetch("https://api.github.com/repos/byMarcelin/nearwire/releases/latest", {
      headers: { Accept: "application/vnd.github+json" },
      signal: AbortSignal.timeout(4500),
    });
    if (!response.ok && response.status !== 404) return;
    const release = response.ok ? await response.json() : { assets: [] };
    const assets = new Map(release.assets.map(asset => [asset.name, asset]));
    const releaseUrl = release.html_url || releases;
    const available = [];
    const isDownload = (asset) => asset?.state === "uploaded" &&
      asset.browser_download_url?.startsWith(`${releases}/download/`);
    for (const card of cards) {
      const link = card.querySelector("a");
      const portable = card.querySelector("[data-portable]");
      const setup = assets.get(link.dataset.filename);
      const zip = portable && assets.get(portable.dataset.portable);
      const asset = isDownload(setup) ? setup : isDownload(zip) ? zip : null;
      if (portable) {
        portable.hidden = !isDownload(setup) || !isDownload(zip);
        if (!portable.hidden) portable.href = zip.browser_download_url;
      }
      if (asset) {
        link.href = asset.browser_download_url;
        if (asset === zip) link.textContent = "Download portable ZIP";
        const size = (asset.size / 1048576).toFixed(1);
        card.querySelector("p").textContent += ` · ${size} MiB`;
        available.push(card);
      } else {
        link.href = releaseUrl;
        link.textContent = "Check release";
        card.classList.add("pending");
      }
    }
    releaseNote.textContent = available.length
      ? `Latest release ${release.tag_name}`
      : "Release packages will appear here as soon as they’re published.";
    if (chosen && available.includes(chosen)) {
      primary.href = chosen.querySelector("a").href;
    } else if (chosen) {
      primary.href = available.length ? "#download" : releaseUrl;
      primary.textContent = available.length ? "See available downloads" : "Check release status";
      note.textContent = `${deviceName} detected · Package pending`;
    }
  } catch {
    // The static short links still point at the latest release assets.
  }
}

showRelease();
