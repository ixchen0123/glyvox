// Separate HTTP route. HTTPS assets stay on the static asset delivery path.
export default {
  fetch(request: Request): Response {
    const url = new URL(request.url);
    if (url.protocol !== "http:" || url.host !== "glyvox.com") {
      return new Response(null, { status: 404 });
    }
    url.protocol = "https:";
    return Response.redirect(url.href, 308);
  },
};
