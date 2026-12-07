// Sends the feedback form (FeedbackForm.astro) in place. The browser has
// already checked the required, length and email constraints when `submit`
// fires. The Worker (worker/feedback.ts) answers 200 for a sent message,
// 429 when this network sent too many and 400 for fields it refuses; any
// other answer or a network error keeps the text in the form to try again.

const shownAt = performance.now();

for (const form of document.querySelectorAll<HTMLFormElement>(
  "form[data-feedback]",
)) {
  const status = form.querySelector<HTMLElement>("[data-feedback-status]")!;
  const submit = form.querySelector<HTMLButtonElement>(
    "[data-feedback-submit]",
  )!;
  const say = (message: string) => {
    status.textContent = message;
  };

  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (submit.disabled) return;
    const fields = Object.fromEntries(new FormData(form)) as Record<
      string,
      string
    >;
    fields.elapsed = String(Math.round(performance.now() - shownAt));
    // The version fields belong to problems; an idea sends none.
    if (fields.kind === "idea") {
      delete fields.version;
      delete fields.mac;
    }

    submit.disabled = true;
    form.setAttribute("aria-busy", "true");
    say(form.dataset.sending ?? "");
    let answer = 0;
    try {
      const response = await fetch(form.action, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(fields),
      });
      answer = response.status;
    } catch {
      answer = 0;
    } finally {
      submit.disabled = false;
      form.removeAttribute("aria-busy");
    }

    if (answer === 200) {
      say("");
      form.reset();
      form.dispatchEvent(new Event("change", { bubbles: true }));
      // :target shows the thank-you note in place of the form.
      location.hash = "sent";
      document.getElementById("sent")?.focus();
      return;
    }
    say(
      (answer === 429
        ? form.dataset.busy
        : answer === 400
          ? form.dataset.invalid
          : form.dataset.failed) ?? "",
    );
  });

  // Going back to the form from the thank-you note starts a fresh message.
  window.addEventListener("hashchange", () => {
    if (location.hash === "#feedback-form") say("");
  });
}
