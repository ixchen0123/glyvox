import { classify, actions } from "../lib/growth";

const current = classify(location.pathname);
function send(action: string, target?: string) {
  if (
    !current ||
    location.origin !== "https://glyvox.com" ||
    import.meta.env.PUBLIC_SITE_ENV === "dev" ||
    navigator.webdriver ||
    navigator.doNotTrack === "1" ||
    (navigator as Navigator & { globalPrivacyControl?: boolean })
      .globalPrivacyControl ||
    document.visibilityState !== "visible" ||
    !actions.includes(action)
  )
    return;
  const value = [
    action,
    current.locale,
    current.page,
    ...(target ? [target] : []),
  ].join("/");
  void fetch("/api/growth", {
    method: "POST",
    headers: { "X-Glyvox-Action": value },
    credentials: "omit",
    keepalive: true,
    referrerPolicy: "no-referrer",
    redirect: "error",
  }).catch(() => {});
}
if (current) {
  if (document.visibilityState === "visible") send("visit");
  else
    document.addEventListener("visibilitychange", () => send("visit"), {
      once: true,
    });
  document.addEventListener(
    "click",
    (event) => {
      if (!event.isTrusted || !(event.target instanceof Element)) return;
      const node = event.target.closest<HTMLElement>("a,button,summary");
      if (!node) return;
      if (node instanceof HTMLAnchorElement) {
        if (
          node.origin === "https://github.com" &&
          /^\/ixchen0123\/glyvox(?:\/|$)/.test(node.pathname)
        )
          send("github");
        else if (
          node.origin === location.origin &&
          node.pathname !== location.pathname &&
          node.pathname.includes("/guides/")
        ) {
          const dest = classify(node.pathname);
          if (dest && dest.page !== "guides") send("guide", dest.page);
        }
      } else if (node.matches(".mac-download button")) send("copy");
      else if (
        node.matches("[data-play]") &&
        !node.closest(
          '[data-state="listening"],[data-state="decoding"],[data-state="refining"],[data-state="typing"]',
        )
      )
        send("play");
      else if (
        node.dataset.profile &&
        node.getAttribute("aria-pressed") !== "true"
      )
        send(node.dataset.profile);
      else if (node.matches(".question-list details:not([open]) > summary"))
        send("faq");
      else if (node.matches(".more-features:not([open]) > summary"))
        send("more");
    },
    true,
  );
  document.addEventListener("change", (event) => {
    const field = event.target;
    if (
      event.isTrusted &&
      field instanceof HTMLInputElement &&
      field.matches(".pipe-card input[type=radio]:checked") &&
      ["pipeline-speech", "pipeline-refinement"].includes(field.name)
    ) {
      send(field.name.slice(9) + "-" + field.value);
    }
  });
}
