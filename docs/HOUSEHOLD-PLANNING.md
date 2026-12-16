# Household planning

These tools use the existing annual Household plan. A named adult planning seat does not confer access to a household’s shopping list, spending or meal records. Access to the current shop and its records is checked separately. Private tools work on the device. The app keeps manual planning, shopping and edits available when membership is unavailable.

## Where to start

| Tool | Start here | Shopper decision |
| --- | --- | --- |
| 01 · Compare two plans | Dinners → This week, beside upcoming nights | Pick four upcoming nights and a spending limit. Compare cost and prep time, hold nights steady and review the whole basket before adding dinners. A free one-night comparison can be tried with eligible recipes. |
| 02 · Repair this week | Dinners → View week, or recovery after a short pickup | Compare available moves, check prep and protected portions, then approve the linked changes. Undo is available while the review is current. |
| 03 · Trim the cart | Shop → Shop in store → List options, or the over-limit subtotal | Keep essentials locked. Review lower prices separately from items deferred until the next shop. The limit is already net of any reserve. |
| 04 · Recurring shop | History → Receipts and drafts, or running-low staples | Check purchases repeated on different days in the last 30 days against stock and the selected list. Approve additions and optionally save a kit. Nothing is automatically ordered. |
| 05 · Plan to payday | History → Prices and period budgets | Choose a date and protect a later trip. Check the remaining nights, edit limits and review revisions after spending is recorded in the shared shop. A private receipt stays private. |
| 06 · Is another stop worth it? | Dinners → Compare two store trips, or two entered quotes in the household | Compare whole packs on current quotes with the extra stop, fees, minimums and coupons included. Inspect the breakdown. Incomplete or inconclusive quotes stay unresolved. |
| 07 · Agree on dinners | Dinners → Shared meal plan | The shopper shares a shortlist with one other authorized adult. The second adult privately considers options and sends a proposed schedule. Both can see the reviewed choices, fallback nights and cooks. Approval leaves the grocery list and meal dates unchanged. |
| 08 · Check pack changes | Shop → Compare packs, receipt review, or price history | Review a like-for-like change in cost per usable unit. Verify both current shelf prices before choosing a pack for this trip. |
| 09 · Fit dinner into busy nights | Dinners → View week | Mark busy times by hand or select calendars. Check the moves and prep tasks before saving. Only approved dinner dates and prep tasks persist. |

The membership guide groups tools by what the shopper is trying to decide. A membership sheet opened during an edit returns to that edit. The shopper can leave each preview without buying a subscription.

## Data and rollout

- Apply the versioned service migrations in order before deploying the new service. Migration 096 adds the [dinner agreement API](../service/API-SHARED-MEALS.md) and its expiry and access rules. Migration 097 indexes the three foreign keys for the existing home-item checks. Neither migration requires edits to a past migration.
- A server advertises `dinner_agreement` to eligible clients. Test approved schedules with two separate adults, including withdrawal, freeze, pickup and revoked access. Private votes and reasons are not part of the request. A published choice can still imply a preference when the shortlist is small.
- Calendar reading is optional. iOS requires full Calendar access for event reads. The user chooses which calendars to check in this screen. EventKit queries are bounded to selected calendars and meal windows. The app keeps time intervals in memory and excludes event names, notes, attendees and locations from the planning model. Close the editor to disconnect. Test changing permissions and moving events on a device before distribution.
- Store quotes, receipt evidence and pack prices come from the shopper’s records or inputs. No retailer login or checkout transfer is included. No new analytics service is required.

## Interaction references

The placement and review steps draw on [Crouton’s weekly planning](https://mobbin.com/flows/34a8aaab-e859-40df-8ca1-ad8b16f6a5b3?tab=screens), [Instacart’s substitution choices](https://mobbin.com/flows/66bd52c5-cbd0-4c7a-b80b-1ebdb0bf20b3?tab=screens) and [recurring item controls](https://mobbin.com/flows/b3b2adc9-e6f2-4b60-a402-d048fb31d2ed?tab=screens), [Cleo’s adjustable budget](https://mobbin.com/flows/725158cd-5752-436e-a524-1a682fb697fd?tab=screens) and [Partiful’s date choices](https://mobbin.com/flows/3d95fdd6-fede-4b1c-b7eb-6b4d17115642?tab=screens).
