// Sends the feedback form (FeedbackForm.astro) in place. The browser has
// already checked the required, length and email constraints when `submit`
// fires. The Worker (worker/feedback.ts) answers 200 for a sent message,
// 429 when this network sent too many and 400 for fields or images it
// refuses; any other answer or a network error keeps the text and images in
// the form to try again.
//
// Images: up to three, chosen, pasted or dropped, shown as thumbnails. One
// the Worker would refuse for its size or type (over 6 MB, or a format such
// as HEIC that the browser can decode) is redrawn as a JPEG small enough to
// send; the Worker still checks the bytes and removes their metadata.

const shownAt = performance.now();

const maxImages = 3;
const maxBytes = 6 * 1024 * 1024;
const sendable = new Set([
  "image/png",
  "image/jpeg",
  "image/webp",
  "image/gif",
]);

type Shrunk = File | "unreadable" | "large";

async function sendableImage(file: File): Promise<Shrunk> {
  if (sendable.has(file.type) && file.size <= maxBytes) return file;
  let bitmap: ImageBitmap;
  try {
    bitmap = await createImageBitmap(file);
  } catch {
    return "unreadable";
  }
  let scale = Math.min(1, 4096 / Math.max(bitmap.width, bitmap.height));
  const canvas = document.createElement("canvas");
  for (let attempt = 0; attempt < 6; attempt++) {
    canvas.width = Math.max(1, Math.round(bitmap.width * scale));
    canvas.height = Math.max(1, Math.round(bitmap.height * scale));
    const context = canvas.getContext("2d")!;
    // JPEG has no transparency: put transparent pixels on white.
    context.fillStyle = "#fff";
    context.fillRect(0, 0, canvas.width, canvas.height);
    context.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
    const blob = await new Promise<Blob | null>((done) =>
      canvas.toBlob(done, "image/jpeg", 0.88),
    );
    if (blob && blob.size <= maxBytes) {
      bitmap.close();
      const name = file.name.replace(/\.[^.]*$/, "") || "image";
      return new File([blob], `${name}.jpg`, { type: "image/jpeg" });
    }
    scale *= 0.75;
  }
  bitmap.close();
  return "large";
}

const removeIcon =
  '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M4.5 4.5l7 7M11.5 4.5l-7 7"></path></svg>';

function setUpImages(form: HTMLFormElement) {
  const field = form.querySelector<HTMLElement>("[data-images]");
  if (!field) return null;
  const list = field.querySelector<HTMLUListElement>("[data-images-list]")!;
  const input = field.querySelector<HTMLInputElement>("[data-images-input]")!;
  const pick = input.closest("label")!;
  const status = field.querySelector<HTMLElement>("[data-images-status]")!;
  const counts = JSON.parse(field.dataset.counts ?? "[]") as string[];
  const images: { file: File; url: string }[] = [];
  let pending = 0;

  const render = (message = "") => {
    list.replaceChildren(
      ...images.map(({ file, url }, index) => {
        const item = document.createElement("li");
        item.className = "feedback-thumb";
        const picture = document.createElement("img");
        picture.src = url;
        picture.alt = file.name;
        const remove = document.createElement("button");
        remove.type = "button";
        remove.className = "feedback-thumb-remove";
        const name = (field.dataset.remove ?? "{name}").replace(
          "{name}",
          file.name,
        );
        remove.setAttribute("aria-label", name);
        remove.title = name;
        remove.innerHTML = removeIcon;
        remove.addEventListener("click", () => {
          URL.revokeObjectURL(url);
          images.splice(index, 1);
          render(counts[images.length]);
          input.focus();
        });
        item.append(picture, remove);
        return item;
      }),
    );
    list.hidden = images.length === 0;
    pick.hidden = images.length + pending >= maxImages;
    status.textContent = message;
  };

  const add = async (files: Iterable<File>) => {
    let message = "";
    const chosen = [...files].filter(
      (file) => file.type.startsWith("image/") || file.type === "",
    );
    for (const file of chosen) {
      if (images.length + pending >= maxImages) {
        message = field.dataset.full ?? "";
        break;
      }
      pending++;
      const ready = await sendableImage(file);
      pending--;
      if (ready === "unreadable") message = field.dataset.unreadable ?? "";
      else if (ready === "large") message = field.dataset.tooLarge ?? "";
      else images.push({ file: ready, url: URL.createObjectURL(ready) });
    }
    render(message || counts[images.length]);
  };

  input.addEventListener("change", () => {
    const files = [...(input.files ?? [])];
    input.value = "";
    void add(files);
  });

  // A screenshot on the clipboard can be pasted anywhere in the form; text
  // pastes are left alone.
  form.addEventListener("paste", (event) => {
    const files = [...(event.clipboardData?.files ?? [])].filter((file) =>
      file.type.startsWith("image/"),
    );
    if (!files.length) return;
    event.preventDefault();
    void add(files);
  });

  const carriesFiles = (event: DragEvent) =>
    event.dataTransfer?.types.includes("Files") ?? false;
  let depth = 0;
  form.addEventListener("dragenter", (event) => {
    if (!carriesFiles(event)) return;
    depth++;
    field.classList.add("is-dropping");
  });
  form.addEventListener("dragleave", (event) => {
    if (!carriesFiles(event)) return;
    if (--depth <= 0) {
      depth = 0;
      field.classList.remove("is-dropping");
    }
  });
  form.addEventListener("dragover", (event) => {
    if (!carriesFiles(event)) return;
    event.preventDefault();
    event.dataTransfer!.dropEffect = "copy";
  });
  form.addEventListener("drop", (event) => {
    if (!carriesFiles(event)) return;
    event.preventDefault();
    depth = 0;
    field.classList.remove("is-dropping");
    void add(event.dataTransfer?.files ?? []);
  });

  return {
    files: () => images.map(({ file }) => file),
    clear: () => {
      for (const { url } of images) URL.revokeObjectURL(url);
      images.length = 0;
      render();
    },
  };
}

for (const form of document.querySelectorAll<HTMLFormElement>(
  "form[data-feedback]",
)) {
  const status = form.querySelector<HTMLElement>("[data-feedback-status]")!;
  const submit = form.querySelector<HTMLButtonElement>(
    "[data-feedback-submit]",
  )!;
  const images = setUpImages(form);
  const say = (message: string) => {
    status.textContent = message;
  };

  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (submit.disabled) return;
    const body = new FormData(form);
    body.set("elapsed", String(Math.round(performance.now() - shownAt)));
    // The version fields belong to problems; an idea sends none.
    if (body.get("kind") === "idea") {
      body.delete("version");
      body.delete("mac");
    }
    body.delete("images");
    for (const file of images?.files() ?? []) body.append("images", file);

    submit.disabled = true;
    form.setAttribute("aria-busy", "true");
    say(form.dataset.sending ?? "");
    let answer = 0;
    let error = "";
    try {
      const response = await fetch(form.action, {
        method: "POST",
        headers: { Accept: "application/json" },
        body,
      });
      answer = response.status;
      if (!response.ok)
        error =
          ((await response.json().catch(() => ({}))) as { error?: string })
            .error ?? "";
    } catch {
      answer = 0;
    } finally {
      submit.disabled = false;
      form.removeAttribute("aria-busy");
    }

    if (answer === 200) {
      say("");
      form.reset();
      images?.clear();
      form.dispatchEvent(new Event("change", { bubbles: true }));
      // :target shows the thank-you note in place of the form.
      location.hash = "sent";
      document.getElementById("sent")?.focus();
      return;
    }
    say(
      (answer === 429
        ? form.dataset.busy
        : error === "images" || answer === 413
          ? form.dataset.imagesInvalid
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
