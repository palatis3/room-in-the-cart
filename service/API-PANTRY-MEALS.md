# Optional ideas from the whole kitchen

The iPhone checks stock locally. Opening the kitchen, adding a grocery, and looking up availability never send foods to a provider. An adult reviews the names from all storage areas, can remove any of them, and explicitly sends one request. Leave personal details out of food names. For uncertain amounts, review the amount before cooking.

The authenticated household `language-assistance/pantry-meals` route requires a signed-in adult, current device and household scope. GET reports availability only. POST accepts version 3, one random request ID, issue time in milliseconds, consent, language (en or es), and 2–200 distinct approved names within 8 KiB. It rejects extra fields. Older `pantry-ideas` versions still require their original allowlists and never authorize free-form names.

Only the language, names and public recipe catalog go to the provider. No tools, saved response or automatic retries. The service accepts only catalog codes and predefined dish formats with distinct in-range positions in the reviewed list. The phone checks its own eligible recipe matches before offering a recipe and shows new combinations separately. They cannot change a list, authorize stock use, or supply cooking or safety instructions. Changes of account, device, input or app visibility invalidate the review.

## Deployment

Use a server-only sensitive `OPENAI_API_KEY` and `PANTRY_IDEAS_ENABLED=true` only after verifying the provider, notice and scope. Never expose the credential in the app. Set `PANTRY_IDEAS_ACCOUNT_DAILY_REQUESTS`, `PANTRY_IDEAS_DAILY_USD_MICROS` and `PANTRY_IDEAS_MAX_REQUEST_USD_MICROS`. The whole-kitchen feature requires at least 16000 microdollars per request. Review the provider's price against the bounded input, schema and 512 output tokens before enabling. Both routes reserve against the same per-account and global UTC-day counters before a provider call. These are admission controls, not provider billing limits. Disable the feature and redeploy to stop new calls.

The app build uses the configured service address and email sign-in setting. Older builds, offline use, and unavailable online requests retain the existing local experience.
