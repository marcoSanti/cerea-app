#!/usr/bin/env node
// Stands in for the user's browser in the app's sign-in. Copied beside run.mjs.
import { chromium, expect } from "playwright/test";

const [, , url, press = "allow"] = process.argv;
// CHROMIUM empty: the browser Playwright installed.
const executablePath = process.env.CHROMIUM ?? "/opt/pw-browsers/chromium";
const browser = await chromium.launch(executablePath ? { executablePath } : {});
try {
	// The test server's HTTPS way in has a self-signed certificate.
	const page = await browser.newPage({ ignoreHTTPSErrors: url.startsWith("https://127.0.0.1:") });
	await page.goto(url);
	await page.getByRole("button", { name: "Sign in", exact: true }).click();
	if (new URL(url).searchParams.get("client_id") === "opencode-enrollment") {
		// galopin pairing this computer: the provider sends the browser straight back to it.
		await page.waitForURL((back) => back.hostname === "127.0.0.1" && back.searchParams.has("code"), { timeout: 30_000 });
		console.log("drive: signed in for galopin, its listener answered");
	} else {
		if (press === "back") {
			await page.locator('main a[href^="http://127.0.0.1:"]').first().click();
		} else {
			await expect(page.getByTestId("app-sign-in-name")).toHaveText(process.env.CEREA_APP_NAME ?? "Cerea core test");
			// Not by its words: the page is in the account's language, which a test before may have changed.
			await page.locator(`button[name="decision"][value="${press === "cancel" ? "cancel" : "allow"}"]`).click();
		}
		await expect(page.getByText("You can close this window and return to the app.")).toBeVisible();
		console.log(`drive: pressed ${press}, the app's listener answered`);
	}
} finally {
	await browser.close();
}
