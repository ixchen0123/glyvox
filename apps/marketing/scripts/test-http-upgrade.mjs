import assert from "node:assert/strict";
import { test } from "node:test";
import upgrade from "../worker/http-upgrade.ts";

test("permanent HTTPS redirects preserve paths, encoding, queries and method", () => {
  for (const path of [
    "/",
    "/zh-tw/guides/?a=1&a=2",
    "/%E6%B8%AC%2F",
    "//other.example/",
    "/api/feedback",
  ]) {
    const response = upgrade.fetch(
      new Request("http://glyvox.com" + path, { method: "POST" }),
    );
    assert.equal(response.status, 308);
    assert.equal(response.headers.get("location"), "https://glyvox.com" + path);
  }
});
test("never redirect HTTPS or another host", () => {
  for (const url of [
    "https://glyvox.com/",
    "http://dev.glyvox.com/",
    "http://glyvox.com.example/",
  ]) {
    const response = upgrade.fetch(new Request(url));
    assert.equal(response.status, 404);
    assert.equal(response.headers.get("location"), null);
  }
});
