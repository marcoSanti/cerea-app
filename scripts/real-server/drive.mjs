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
	if (press === "back") {
		await page.getByRole("link", { name: "Back to the app", exact: true }).click();
	} else {
		await expect(page.getByTestId("app-sign-in-name")).toHaveText(process.env.CEREA_APP_NAME ?? "Cerea core test");
		await page.getByRole("button", { name: press === "cancel" ? "Cancel" : "Allow", exact: true }).click();
	}
	await expect(page.getByText("You can close this window and return to the app.")).toBeVisible();
	console.log(`drive: pressed ${press}, the app's listener answered`);
} finally {
	await browser.close();
}
