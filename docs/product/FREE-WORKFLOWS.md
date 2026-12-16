# Room in the Cart · Free workflows

The first visit should answer “What can I make, and what am I missing?” A returning shopper should be able to act from the grocery or dinner already in front of them. The app keeps Pantry, Shop, Dinners and History as its four destinations.

## Where the ten workflows belong

| When someone needs help | Where they start | What the app should do |
| --- | --- | --- |
| 01 · I have three foods | Pantry before setup, on an empty shelf, or in Pantry tools | Offer names from recent receipts and the recipe catalog. Ask for amounts only in the matching unit. Show dinners for two and one-item gaps. Review the destination before adding a shortage. |
| 02 · We eat this often | Dinners → My recipes, then Shop → Reuse → Favorite dinners on the next trip | Keep three reusable choices across recipes and accepted dinners. Review missing ingredients directly from an editable list. Choosing a fourth keeps the original recipe and existing meal plans. |
| 03 · What will this recipe cost tonight? | Dinners → recipe review, including reviewed text, links and screenshots | Review servings and pantry matches beside the ingredients. Price whole packs, call out unknowns, then add groceries. Return to the original to save it independently. |
| 04 · Is there enough at home? | Grocery details or Shop in store → Ask someone at home. The other adult opens Checks at home in the shared shop or Household. | Show the recipient, answer, time and optional count. The shopper decides whether to buy. A reply changes neither stock nor the list. |
| 05 · Which pack should I get? | Shop → grocery details → Product and backup, also available through Staples | Show the first choice, backup and ask-first reminder beside the item. A helper can flag a mismatch for the shopper. Photos remain private. |
| 06 · Do I really need to recount everything? | Pantry → Quick pantry check | Prioritize conflicts, due checks, unknowns and older counts. Review up to five, then save answers and selected shopping additions. “Still here” confirms presence only. |
| 07 · Plans changed and there’s no time to shop | Dinners → 15 minutes, no shopping, also in Pantry tools | Check unreserved food and equipment. Offer a feasible meal and a backup when available. Resolve one uncertain count if that is the only gap. Keep the old plan intact. |
| 08 · The store missed my discount | Reviewed coupon discrepancy → Recover missing discount, then the list’s follow-up | Show only the relevant receipt line and offer terms to the store. Set an in-app follow-up. Record the actual credit separately after it posts. |
| 09 · Can I take a serving? | Saved cooking result → Create container label, then Pantry tools → Leftover labels | Share or print a dated label. Scan or type its private code in the original pantry, check current holds and confirm one serving. |
| 10 · We bought too much last time | Pantry discard → optional reason, then the matching unchecked grocery in Shop | Keep the original reason in History. Surface a smaller pack only with supporting evidence. Permanent dismissal removes the reminder for that food. |

## Design decisions

- **Keep setup optional.** Three foods is a temporary worksheet. It uses exact ingredient matches from the bundled catalog. A receipt supplies a name only. Blank counts stay uncertain. Held amounts in this worksheet come from the shopper. The fast dinner for an established pantry uses its recorded stock and reservations.
- **Keep the decision near its consequence.** Put list actions by the grocery and the cost estimate in the source review. History retains the evidence. Settings is only a secondary way to find shared questions.
- **Give the pear a job.** The cook introduces meal ideas, the calculator accompanies pricing and the check mark confirms a completed action. Use journal headings, familiar plum buttons, short text and symbols alongside color. Large text can scroll past the main action without covering the next input.
- **Show uncertainty.** Unknown prices are excluded from the subtotal. Manually entered pack prices apply to this review. The coupon’s expected amount comes from the shopper because terms may omit a monetary value. A posted credit does not rewrite receipt totals.
- **Keep edits reversible where possible.** Review a new shopping list before adding to it when an order is locked. Keep previous favorites available. Report partial saves if a check updates stock but a shopping addition fails.

## Boundaries and rollout

Free imports retain their existing allowance. Automatic rotation and other Household planning tools retain their existing access rules. The three-slot allowance affects reuse. Backups with additional accepted favorites or coupon recovery data use the existing second ledger format.

[Private item checks](../../service/API-TRIP-COORDINATION.md#private-item-checks-on-free) require migration 095, service rollout and the existing shared-content safety configuration. The server offers the capability only for an authorized draft shared shop. The inbox refreshes while open. No push notification is sent. Confirm both roles, an expired question, withdrawal and a restored backup in a configured environment before release.

A shared container label is a readable snapshot. Anyone holding the image can see its printed fields. Its code contains no personal details or public URL and only resolves in the originating, authorized private pantry. The code alone grants no access.

## What informed the layout

The ten items correspond to the free sections of *Room in the Cart | 20 workflow opportunities*. The review used [AnyList’s recipe workflow](https://www.anylist.com/recipes) and [ReciMe’s import and planning flow](https://www.recime.app/) as references for keeping recipes close to their shopping actions. The app’s own quantities, holds and purchase evidence determine what is safe to offer.

Two Mobbin comparisons informed the final review. [Crouton’s grocery selection](https://mobbin.com/flows/616ef77e-cbf5-486b-a4c3-9219f0e8b0e3?tab=screens) shows which ingredients will carry over. The recipe review here lets the shopper skip an unlinked ingredient in one tap and names both the count and destination in the final action. When the same shopper reopens a favorite, an unchanged, still-open grocery added from that exact recipe is marked as already on the list. A similar product name alone is insufficient. [Instacart’s replacement flow](https://mobbin.com/flows/fed4bc84-2ae0-4c53-9fc8-578c230a23f6?tab=screens) keeps the choice with the product. Room keeps its backup and ask-first instruction with the grocery across trips.

## Acceptance walkthrough

1. Start without a pantry. Try cooked beans, tortillas and shredded cabbage. Leave counts blank, then enter 1 cup, 4 tortillas and 1 cup. Confirm stovetop access. Review corn for the alternative. Check that only the reviewed amount reaches Shop.
2. Paste a two-serving recipe with 3 cups of rice and 2 eggs. Enter a 2-cup pack at $3. Skip the eggs, check the one-item action, then include them again. The priced subtotal is $6 for two groceries because the eggs are unpriced. Open the list, return, save the recipe and find it from Reuse.
3. Pin a preferred package with a backup. Reopen Shop. Confirm the grocery is still unchecked, both choices are visible and a helper receives only the information approved for sharing.
4. Save a discard reason, find it on the next matching list and dismiss it. In a separate check, choose Later on an unknown amount. Confirm no stock change.
5. Use a no-shop dinner and protect lunch. Open a printed code after a new reservation has reduced the available amount. Check that an invalid or newly unavailable serving cannot be claimed.
6. Follow a coupon from the reviewed discrepancy to a store note and a partial credit. Check that unrelated items and private follow-up details are absent from the note.
