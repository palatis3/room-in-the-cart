# Adult email account admission

The Supabase Before User Created hook checks a declaration on the first email account request. The signup form asks the person to confirm they are 18 or older, then sends `create_user: true` and `data.ritc_adult_signup: "adult-18-v1"` to the email OTP endpoint. Existing-account sign-in sends `create_user: false` and omits metadata. Earlier clients can still request a code for an existing account. The same person retains their existing account and household role after returning.

The declaration is self-reported. Client-editable metadata must never grant a role, seat, guardian consent, or a verified age. The household service separately checks eligibility when someone creates or joins a home. Keep child enrollment closed during this adult-only rollout.

## Enable in one environment

1. Read the project's Auth settings and save the original signup, email rate, and hook settings for rollback. Confirm the existing email provider is enabled, automatic confirmation is off, and `disable_signup` is true.
2. As database owner, apply [adult-signup.sql](adult-signup.sql) to the project's Auth database. The installer creates a private schema with a single invoker function. Verify `supabase_auth_admin` has schema usage and function execution. Verify `anon` and `authenticated` have neither.
3. In Supabase Auth select the Before User Created hook. Set `hook_before_user_created_enabled` to true and `hook_before_user_created_uri` to `pg-functions://postgres/ritc_auth_admission/before_user_created`. Read the settings back with new signups still closed.
4. Qualify the updated client, email transport and hook in Staging. Check declared registration, untagged first-time denial before email, and returning login on an existing account. Verify an existing account keeps its memberships and that a newly verified account starts with no household.
5. Once the updated app is available to the launch audience and the operator releases admissions, set `rate_limit_email_sent` to 3 and `disable_signup` to false in the chosen project. Read back both fields and the selected hook. Monitor accepted sends, throttling and fleet-wide delivery headroom. New signups, returning sign-in and repeat codes share the same hourly email budget.

## Close admission

Set `disable_signup` to true first. Verify new signup is closed and email sign-in for existing accounts stays available. Restore the original hourly email limit if required. If reverting the selector, restore its saved settings only after closing signup. Keep existing identity and membership records.
