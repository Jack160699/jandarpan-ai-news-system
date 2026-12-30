import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { sanitizeReaderReturnUrl } from "@/lib/auth/reader-return-url";

const page = readFileSync("src/features/reader-ds/experience/pages/SignInPage.tsx", "utf8");
const provider = readFileSync("src/providers/ReaderAccountProvider.tsx", "utf8");

describe("reader sign-in page", () => {
  it("only returns readers to same-origin paths", () => {
    for (const bad of ["https://evil.example", "//evil.example", "javascript:alert(1)"]) {
      expect(sanitizeReaderReturnUrl(bad, "/")).toBe("/");
    }
    expect(page).toContain("readSafeNext()");
    expect(page).not.toMatch(/window\.location\.href = next/);
  });

  it("has no countdown and always offers reading without an account", () => {
    expect(page).not.toContain("previewRemaining");
    expect(page).toContain('href="/home"');
  });

  it("ignores the local test cookie in production", () => {
    expect(provider).toContain('process.env.NODE_ENV === "production" || typeof window');
  });
});
