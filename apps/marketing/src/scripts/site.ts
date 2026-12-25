// Every page: the appearance key, the phone menu and links to a question.
//
// The page follows the system's appearance until the visitor chooses. The
// choice stays in this browser (localStorage "theme"), and Layout.astro applies
// it before the first paint.
const root = document.documentElement;
const dark = matchMedia("(prefers-color-scheme: dark)");

for (const key of document.querySelectorAll("[data-theme-toggle]"))
  key.addEventListener("click", () => {
    const now = root.dataset.theme ?? (dark.matches ? "dark" : "light");
    const next = now === "dark" ? "light" : "dark";
    root.dataset.theme = next;
    for (const meta of document.querySelectorAll<HTMLMetaElement>(
      "[name=theme-color]",
    ))
      meta.content = next === "dark" ? "#0e0e0f" : "#ffffff";
    dispatchEvent(new Event("glyvox:theme"));
    try {
      localStorage.setItem("theme", next);
    } catch {
      // Private windows may refuse storage; the choice then lasts this page.
    }
  });

// A menu link to a place on this page closes the menu over it.
const menu = document.getElementById("site-menu");
menu?.addEventListener("click", (event) => {
  if (event.target instanceof Element && event.target.closest("a"))
    menu.hidePopover?.();
});

// A link to a question (ui/Disclosure.astro) opens it. Without JavaScript the
// page still goes there and the question stays closed. This counts nothing:
// growth.ts counts only a press.
const openLinked = () => {
  const question = document
    .getElementById(location.hash.slice(1))
    ?.closest("details");
  if (question) question.open = true;
};
openLinked();
addEventListener("hashchange", openLinked);

export {};
