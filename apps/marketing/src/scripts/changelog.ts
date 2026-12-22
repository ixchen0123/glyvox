// The version menu marks the release family being read (aria-current, shown as
// the caret) and opens on it. The menu is a native popover of links to each
// release, so it opens, closes and jumps without this script.
const menu = document.querySelector<HTMLElement>(".release-menu");
if (menu) setup(menu);

function setup(menu: HTMLElement) {
  const links = [
    ...menu.querySelectorAll<HTMLAnchorElement>("[data-release-link]"),
  ];
  const releases = links.map((link) =>
    document.getElementById(link.hash.slice(1))!,
  );
  let frame = 0;
  let selected: HTMLAnchorElement | undefined;

  const update = () => {
    frame = 0;
    // A release is being read once it passes a line below the header.
    const line = Math.min(200, innerHeight * 0.3);
    const passed = releases.findLastIndex(
      (release) => release.getBoundingClientRect().top <= line,
    );
    const link = links[Math.max(0, passed)];
    if (link === selected) return;
    selected?.removeAttribute("aria-current");
    link.setAttribute("aria-current", "location");
    selected = link;
  };
  const schedule = () => {
    if (!frame) frame = requestAnimationFrame(update);
  };
  addEventListener("scroll", schedule, { passive: true });
  addEventListener("resize", schedule);
  update();

  menu.addEventListener("toggle", (event) => {
    if ((event as ToggleEvent).newState === "open")
      selected?.scrollIntoView({ block: "nearest" });
  });
  // Closed before the jump, so the release keeps the focus the closing menu
  // would otherwise hand back to its key.
  menu.addEventListener("click", (event) => {
    if ((event.target as Element).closest("[data-release-link]"))
      menu.hidePopover();
  });
}

export {};
