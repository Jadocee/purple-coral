# The household ledger

Each partner keeps a budget of their own in Actual, private from the other,
and the two of you still need one answer to "who owes whom". The ledger gives
it inside each budget: an account that holds what the other owes, fed from
every shared purchase and every settlement, and a job that copies each
partner's shares into the other's account so that neither types the other's
purchases.

## For the two of you

- **Import every account's statement into your own budget at least once a
  week.** Choose OFX or QFX in your bank's download options where it offers
  them. With a CSV file, match the bank's description column to **Payee** in
  Actual's import window.
- **Put shared spending in a category under `Shared`**: groceries, rent,
  bills. Do it at the import or days later. Within 15 minutes your share
  stays in that category and the rest moves to `IOU <partner>`.
- **Something wholly the other's**, their present or their bill: write
  `#theirs` in its notes.
- **Never type the other's share.** The rows in your IOU account whose notes
  start "<partner> paid:" are made for you from what they categorised.
- **Settle up by bank transfer**, with the reference you agreed, such as
  `IOU SETTLE`, in its description. Each of you imports your own statement,
  and both IOU accounts move.
- **`IOU <partner>`'s balance**: positive, they owe you. Negative, you owe
  them.
- **Banking with Up?** Its feed can bring your transactions in for you
  (section 11): then import no statement for the accounts it feeds, and
  type the settlement reference in an Up payment's message.
- **Sharing a 2Up account?** It has a budget of its own that both of you
  can open, filled for you, and what each of you moves into it shows in
  your own budget under `Joint` (section 12).
- **Renting?** Type the landlord's reference on every rent payment. The
  dashboard page `Rent` in Actual says where rent stands, and your phones
  hear when it is due, paid or behind (section 13).
- **Schedule every bill in Actual**, under Schedules, with the account it
  is paid from. Your phones hear when one is due, when one is past its date
  with no payment linked to it and when an account may not cover what is
  due out of it, and their calendars show each one (section 14).
- If the ledger stops, an alert reaches both your phones, and whoever looks
  after the server looks into it (section 8).

The rest of this document is the detail behind those habits, for whoever
looks after the server.

## The job

It is `tools/household`, run by `scripts/household.sh`:

```bash
make household          # the job's account in Actual, the budgets, then the model
make household-check    # report where either budget differs from it
make mirror             # split what the rules missed, copy each partner's shares across, once, now
make mirror DRY_RUN=1   # say what that would change, change nothing
make feeds              # fetch Up's feed and import it, once, now (section 11)
make feeds DRY_RUN=1    # fetch it, and say what the import would add
make settle             # who owes whom, from both budgets
make rent               # where rent stands, printed, its schedule and page kept (section 13)
make rent DRY_RUN=1     # print it, change nothing in Actual
make bills              # the bills due, late or short, printed, the calendar written (section 14)
make bills DRY_RUN=1    # print them, write nothing
make bills-calendar     # the calendar's address, for each phone
```

With `HOUSEHOLD_MIRROR=true`, `personal-household.timer` runs the mirror
every 15 minutes, with Up's feed first while `HOUSEHOLD_UP=true`, and
reports a failure to `ALERT_URL`. With `HOUSEHOLD_RENT=true`,
`personal-rent.timer` keeps the rent book each morning and sends its
notices to `HOUSEHOLD_ALERT_URL`, or to `ALERT_URL` while it is empty. With
`HOUSEHOLD_BILLS=true`, `personal-bills.timer` reads the bills each morning,
writes their calendar and sends their notices there too.

## 1. The model

In each partner's budget, `make household` creates and then keeps:

- **An account `IOU <partner>`, on budget.** Its balance is what the partner
  owes you: positive, they owe you. Negative, you owe them. The two accounts
  are the same debt seen from each side, so Alice's `IOU Bob` and Bob's
  `IOU Alice` always sum to zero, and the job checks that they do. On budget,
  because a transfer between two on-budget accounts needs no category and
  moves no money out of the budget: only your share of a purchase reaches its
  category, and what the partner owes you still counts as yours until it is
  paid. An off-budget account would need a category on every transfer to it,
  and could not carry one on a share the partner paid.
- **A category group `Shared`**, with the categories
  `config/static/household/categories.txt` lists. A purchase in any of them,
  from one of your real accounts, is a shared one.
- **Three rules**, which the job recognises by what they do, since Actual's
  rules carry no name:

| Rule | Stage | Fires on | Does |
|---|---|---|---|
| S | post | a category in `Shared`, on one of your accounts in `HOUSEHOLD_<X>_ACCOUNTS`, with no `#theirs` in the notes | splits it: your percentage stays in its category, the rest becomes a transfer into `IOU <partner>` with the note "<partner>'s share" |
| G | post | `#theirs` in the notes, on one of those accounts, in any category | splits it: 0% stays, with the category kept on that line, and the whole amount becomes a transfer into `IOU <partner>` |
| T | default | `HOUSEHOLD_<X>_SETTLE_MATCH` in the bank's description, on one of those accounts | makes the whole transaction a transfer with `IOU <partner>`: a settlement |

`HOUSEHOLD_SPLIT` is A's percentage of every shared purchase, and B bears the
rest: with 60, rule S keeps 60% in A's budget and 40% in B's. Each condition
is there for a reason found in testing (section 7): the account test keeps
the IOU account out, where a share entered there would otherwise be split
into a transfer to itself. The `#theirs` test keeps S and G from both firing
on one purchase, which corrupts its lines.

**Categorised after the import.** Actual runs rules on a transaction only as
it is created or imported. Its interface, on the web and the phone, runs
them for a row not yet saved (read in the 26.9.0 and 26.10.0 sources), and
the batch it saves an edit through runs none (tested on both). An Australian
bank's OFX or CSV arrives uncategorised, so most shared purchases are
categorised, or tagged `#theirs`, after their import, where S and G never
see them. Every mirror run therefore first splits them itself, exactly as S
or G would have: your percentage, rounded as Actual rounds it, or 0% for
`#theirs`, stays in the category, and the rest becomes a transfer into
`IOU <partner>` with the same note. It touches only a whole purchase (not
one already split, a split's line, or a transfer) on an account
`HOUSEHOLD_<X>_ACCOUNTS` lists, dated on or after `HOUSEHOLD_SINCE`, and
writes through the batch Actual's interface saves a split with, so the
transfer has its other end. A purchase already split is left alone, so a
second run splits nothing. The test harness gives one purchase its category
at import and its twin the same category after, and the two splits come out
the same, in both budgets. **Run Rules** on selected transactions (the
selection menu in Actual's register, read in the 26.10.0 interface, not
clicked) does the same at once, but never select a purchase already split: a
split rule run again over one corrupts its lines (P3).

**The mirror.** Rule S or G, or the job in their place, leaves in your
`IOU <partner>` account the far end of the split's transfer: a share. The job
copies each share into the partner's IOU account, negated, as a row of its
own: dated the same, in their `Shared` category of the same name, or any of
that name if `Shared` has none, with the merchant as payee and a note
`<you> paid: <merchant> - <your notes>`. Actual lets two groups hold a
category of one name, so a `Groceries` of your own beside `Shared`'s does not
take the copies. Each copy's import ID is `mirror:<your budget's sync ID>:<the
share's ID>`. In the IOU account, the job writes, changes and deletes only
rows whose import ID starts with `mirror:`, dated on or after
`HOUSEHOLD_SINCE`, besides the far end Actual gives the transfer of each split
it makes. A settlement is never copied: each of you imports your own side of
the bank transfer, and rule T moves both IOU accounts. Nor is a copy, which is
no transfer, so nothing is ever copied back.

The job also gives the lines of each shared purchase's split an import ID,
`<the purchase's import ID>#1` and `#2`, or its own ID for a purchase typed
in rather than imported: Actual otherwise matches a later import of the same
amount into a split's line and the new transaction vanishes (pitfall P5,
section 7). The splits it makes carry them from the start. Those import IDs
and its own splits are all it writes into the budget a share came from.

## 2. A worked example

Alice is A and Bob is B, with `HOUSEHOLD_SPLIT=60`. Both settlement texts are
`IOU SETTLE`, the reference they type on every transfer between them.
Amounts in Australian dollars.

| What happens | Alice's budget | Bob's budget | Alice's `IOU Bob` | Bob's `IOU Alice` |
|---|---|---|---|---|
| Alice's card pays Coles 150.00, categorised Groceries | rule S: Groceries 90.00, a transfer of 60.00 into `IOU Bob` | the mirror adds -60.00, Groceries | 60.00 | -60.00 |
| Bob pays Sushi Train 85.00, Dining out | the mirror adds -51.00, Dining out | rule S: Dining out 34.00, 51.00 into `IOU Alice` | 9.00 | -9.00 |
| Alice pays Bob's phone bill, 45.00, Utilities, notes "Bob's phone #theirs" | rule G: Utilities 0.00, 45.00 into `IOU Bob` | the mirror adds -45.00, Utilities | 54.00 | -54.00 |
| Bob transfers 54.00 to Alice, reference `IOU SETTLE` | her bank's +54.00 becomes a transfer from `IOU Bob` (rule T) | his bank's -54.00 becomes a transfer to `IOU Alice` (rule T) | 0.00 | 0.00 |

Had Alice imported the Coles purchase uncategorised and given it Groceries
on the Sunday, the job would have made the same split at its next run.
After the third row, `make settle` says:

```
Alice's budget: Bob owes Alice 54.00
Bob's budget: Bob owes Alice 54.00
OK    IOU Bob and IOU Alice agree
```

and Alice's budget shows Groceries 90.00 and Dining out 51.00 spent, Bob's
Groceries 60.00, Dining out 34.00 and Utilities 45.00: each pays for their
share in their own categories, whoever's card was used. Measured: the first
three rows, imported and run through `scripts/household.sh` against
actual-server 26.9.0, gave these balances, these lines and these totals, and <!-- not a pin -->
`tools/household/test` runs the same purchases and a settlement at every
upgrade, last against 26.12.0.

## 3. Setting it up

Before this, the stack runs and Actual has its owner: the first account to
sign in (docs/02-install.md). For privacy between the two of you, that is
neither of you (Privacy, below).

1. **Authentik, on the gateway.** Invite each partner with the gateway's
   `make invite FOR=<name>`, as anyone else, which gives the account
   `jellyfin-users`, then add both to the group `personal` by hand, as
   docs/02-install.md, section 2, describes: an invitation never grants
   `personal`. The job needs no account there. The gateway keeps its name,
   `actual-bot`, by an account no one can sign in as, so that no guest can
   enrol under it (its `access.yaml`).
2. **Actual, each partner.** Sign in once at `https://budget.${DOMAIN}`.
   Actual makes your account at that first sign-in
   (`ACTUAL_USER_CREATION_MODE=login` in `stacks/budget.yaml`), an ordinary
   one unless you are its owner. Nothing else is needed there: `make
   household` makes a budget you do not have. One you made yourself, before
   or after, is used as it is, found by its name.
3. **`.env`.** A and B are only names for the two sides: A is whoever
   `HOUSEHOLD_SPLIT` measures.

| Variable | Example | What it is |
|---|---|---|
| `HOUSEHOLD_SPLIT` | `60` | A's whole percentage of a shared purchase, 1 to 99, for rule S and the job's own splits alike |
| `HOUSEHOLD_A_NAME` | `Alice` | A's name in notes, and in B's account `IOU Alice` |
| `HOUSEHOLD_A_USER` | `alice` | the name A signs in to Actual with, their Authentik username: the account `make household` makes A's budget for, and hands it to |
| `HOUSEHOLD_A_BUDGET` | `Alice personal` | A's budget, by name: found by name at every run, as its sync ID changes when its owner encrypts it or resets its sync |
| `HOUSEHOLD_A_ACCOUNTS` | `Everyday,Credit card` | A's own accounts that shared purchases are paid from, comma-separated, made empty where missing. Never a joint account (section 4) |
| `HOUSEHOLD_A_SETTLE_MATCH` | `IOU SETTLE` | text in A's bank's description of a transfer to or from B, in any case: the reference you agree to type on every settlement, the same in both, rather than a name each bank prints its own way (section 4) |
| `HOUSEHOLD_B_...` | | the same five for B |
| `HOUSEHOLD_SINCE` | `2026-10-01` | the day the ledger starts: nothing dated earlier is split, copied, changed or deleted |
| `HOUSEHOLD_MIRROR` | `true` | installs `personal-household.timer` |
| `HOUSEHOLD_TOKEN` | empty | the job's session, which `make household` writes here |

4. **`make household`.** It builds the job's image from `tools/household`
   and `up-fetch`'s from `tools/up-fetch`, then, in this order, each step
   only where something is missing:

   - **The job's own account in Actual**, `actual-bot`: an ordinary user,
     and a session that never expires (`ACTUAL_TOKEN_EXPIRATION=never`),
     whose token it writes to `.env` as `HOUSEHOLD_TOKEN`. It writes both
     into Actual's account database as Actual's own OpenID sign-in would, as
     the stack's account, which owns that database. Actual checks a
     session's token against its sessions and users alone
     (`validate-user.ts` at 26.12.0), so the job needs no sign-in, and
     reaches Actual straight over `personal_apps`, with neither Traefik nor
     Authentik in the way. Only once Actual has its owner: the first named
     account to sign in becomes the owner, and the job's made first would
     take that. It then fails, naming the address to sign in at.
   - **The budgets.** A budget `.env` names that Actual does not have is
     made, as Actual's own interface makes a new file, with its default
     categories, once that partner has signed in. As the run ends it is
     theirs, the job keeping its access, which Actual's own sharing cannot
     do (docs/decisions.md). A budget you made yourself is opened to the
     job, as your **User Access Management** would.
   - **The accounts** `HOUSEHOLD_<X>_ACCOUNTS` and the Up maps name, made on
     budget and empty where missing. Up's feed gives each its starting
     balance (section 11). Give any other its own in Actual. A closed one is
     a failure, to reopen in Actual or take out of `.env`.
   - **The model**: the IOU account, the `Shared` group and the three rules.

   Run it again whenever you change one of the values above or the
   categories list. An `IOU <partner>` account someone renamed in Actual, or
   whose partner has a new name in `.env`, is given its name and keeps what
   it holds. `make household-check` says whether everything above
   still holds, and changes nothing. With `HOUSEHOLD_MIRROR=true`,
   `make smoke` runs it daily and fails on what it reports. A rule the job
   made and someone changed is put back, keeping its ID, as long as it is
   still recognisably S, G or T. A rule that makes whole transactions
   transfers with `IOU <partner>` and is not T as the model has it (T with a
   condition deleted, its stage moved or an action added) is named by its ID
   instead. Beside a T it is named as a note. With no T it is named as a
   failure, and the job makes no second T beside it, since the two would
   both take every settlement. Delete it in Actual if it was T, then
   `make household`.
5. **The cut-over.** Set `HOUSEHOLD_SINCE` to the day you start. The check
   adds both IOU accounts whole, so anything already in them must agree
   between the two: accounts `make household` made start at 0. The first run
   splits every whole purchase from that day on that is in a `Shared`
   category or carries `#theirs`, so `make mirror DRY_RUN=1` first, which
   counts them, then `make mirror` and `make settle`.
6. **The timer.** `HOUSEHOLD_MIRROR=true`, then `make reload`, whose
   `schedule` step installs `personal-household.timer`. `false` and
   `make reload` remove it, and `make mirror` still runs the job by hand.

**The job's access.** To take it away, disable `actual-bot` in Actual's
**User Directory**: Actual deletes a disabled user's sessions
(`services/user-service.ts` at 26.12.0, read, not run). `make household`
then fails, naming it, and never enables it again: enable it there to give
the access back. A partner can also take the job's access to their own
budget away under **User Access Management**, which the next `make
household` gives back while `.env` names that budget. A token `.env` already
holds, made by signing `actual-bot` in by hand, is kept as long as it is
still the bot's, and the gateway's `make reload` deactivates that Authentik
account, if it was not already.

The job keeps its copy of each budget in `CONFIG_ROOT/household/budgets`, so
a run downloads only what changed. Backups leave it out, and deleting it
costs one full download. `CONFIG_ROOT/household/household.lock` keeps two
runs from working at once: a second waits up to five minutes for the first,
and a lock its holder stopped refreshing two minutes ago, a run killed
outright, is taken over.

**Privacy.** The job downloads both budgets whole, so it can read all of
both, so can Actual's owner, an administrator, who can open every budget on
the server (`ACTUAL_USER_CREATION_MODE=login` makes everyone else an
ordinary user). For privacy between the two of you, neither need be the
owner: before either partner signs in to Actual for the first time, a third
Authentik account made for it, in `personal`, signs in once in a private
window, which makes it the owner. Close the window, then remove it from
`personal` and deactivate it in Authentik, and both of you are ordinary
users. Activate it, and add it to `personal`, only for
administration, such as disabling a user. Whoever administers Authentik, or
has root on the VM, can still reach both budgets. This keeps them from
either partner's everyday account. End-to-end encryption would keep a
budget from all of these, but the job then needs its password in `.env`
(`HOUSEHOLD_A_E2E_PASSWORD`, `HOUSEHOLD_B_E2E_PASSWORD`), which on this VM
is most of what the encryption protects against. The default is no
encryption on the two budgets, with the disk and the encrypted backups doing
that work. Turning encryption on changes the budget's sync ID: the job finds
it by name and moves its copies' import IDs over at the next run, tested.

## 4. Habits

- **Put shared purchases in a `Shared` category**, at the import or any
  time after. The next run splits it. Actual's own payee rules then repeat
  the category for a merchant once three of its last five purchases are in
  it, but see P11. A purchase in a `Shared` category is always split: to
  keep one whole, give it a category outside `Shared`.
- **Tag a purchase wholly the other's `#theirs`**: their present, their
  bill. The whole amount goes to the IOU account and the category stays on a
  0.00 line. Tag it before you give it a `Shared` category, or give it
  none: one already split by the ratio stays so, until you set its first
  line to 0.00 and its transfer line to the whole amount.
- **Never type the other's share yourself.** The mirror has copied it. Typed
  as well, it counts twice, and the next run fails (section 8). The rows in
  your IOU account whose notes start "<partner> paid:" are the mirror's:
  change the purchase in the payer's budget, not the copy. A copy changed by
  hand is put back at the next run, and one deleted comes back. A copy whose
  category your budget lacks arrives uncategorised. The category you give it
  then stays.
- **Edit a split in Actual's interface**, never by script (P4). If you
  change a purchase's amount after the split appeared, fix both lines with
  **Distribute**, or delete it and enter it again (P3). The mirror follows
  the edited lines, tested.
- The mirror adds the merchants it copies to the other budget's payees.

### Australian banks

None of Actual's bank-sync providers serves an Australian bank, so every
statement is a file each of you downloads from internet banking and imports
(**Import** in the account's register), but for Up, whose own API can feed
it instead (section 11). docs/plans/bank-feeds.md proposes CommBank and ANZ
through open banking. That is not built.

- **At least weekly**, every account in `HOUSEHOLD_<X>_ACCOUNTS`. A
  settlement one budget holds and the other has not matched for 14 days
  fails the run (section 5), and shares wait for the import that carries
  them.
- **OFX or QFX where the bank offers it**, rather than CSV: each transaction
  carries the bank's own ID, which keeps a later import from merging into an
  existing row (P5).
- **A CSV file**: map its description column to **Payee** in the import
  window, which Actual then remembers for the account. Rule T matches the
  bank's description as the import's payee (`imported_payee`), and the
  mirror names the merchant from it. Mapped to Notes, settlements stay
  ordinary transactions. A CSV carries no ID, so Actual matches each row to
  an existing one of the same amount within a week either side: for a
  CSV-only bank, untick **Merge** in the preview for a matched row that is
  not the same transaction (P5).
- **An agreed reference for settlements**, such as `IOU SETTLE`, typed in
  the description of every transfer between you, with both
  `HOUSEHOLD_A_SETTLE_MATCH` and `HOUSEHOLD_B_SETTLE_MATCH` set to it. How a
  name appears on an Osko or PayID transfer varies by bank, and a name also
  matches what is not a settlement, such as a deposit into a joint account
  in both your names. Check on the first settlement that both statements
  carry the reference.

### A joint account

Leave a joint account out of `HOUSEHOLD_<X>_ACCOUNTS`: what it pays for is
both of yours already, and listed, a purchase from it in a `Shared` category
would be split into one partner's IOU account as though that partner alone
had paid. Record each deposit you make into it as your own spending, in a
category of yours outside `Shared`, such as "Joint account": the money has
left your budget, and what each of you puts in is how you share what it
pays. Neither IOU account takes part. Keep the settlement reference off
those deposits. For Up's 2Up, the joint budget does all of this for you
(section 12).

### Another ratio for one purchase

`HOUSEHOLD_SPLIT` is the one ratio for every shared purchase. Rules S and G
and the job know no other. For one purchase at another ratio, split it by
hand in Actual's interface before giving it a category: your part on a line
in its category, a `Shared` one or not, the other's on a line whose payee is
`IOU <partner>`. The mirror copies that line as it copies a rule's, with the
category of the first line that is not the transfer, and gives the lines
import IDs. The job splits nothing already split. Tested with a 70/30 split
saved through the batch Actual's interface saves splits with, not clicked.
On a purchase the job or a rule has split already, change the two lines'
amounts instead.

## 5. Settling up

Settle any time, any amount, by bank transfer, with the reference
`HOUSEHOLD_<X>_SETTLE_MATCH` looks for. Each of you imports your own
statement, and rule T turns each side into a transfer with the IOU account,
so both move together with no copying. Until the second statement is
imported, the mirror notes the settlement as pending. A settlement one
budget holds and the other has not matched, at the opposite amount within a
week either side, for 14 days fails the run, and `make settle` names it.
The job reads settlements from the last 28 days, so the other side of one
it judges, which the other bank may date a week earlier, is always in view.
One still unmatched past 21 days is no longer named, and fails instead as
the difference between the two accounts (section 8).

Settled in cash, or by calling it even: enter it in both budgets as a
transfer between the IOU account and Cash, or any account, on the same day.
The two sides match as a bank transfer's would.

## 6. Seeing the balance

- The IOU account's balance in Actual's sidebar, in each budget.
- `make settle`, which reads both and says whether they agree.
- Actual's Net Worth report filtered to the IOU account for the balance over
  time (read in the 26.10.0 source, not clicked), or a custom report, type
  Net, split by category, for what the other paid for you by category.

## 7. Pitfalls

Found by running each against actual-server 26.9.0 and the API at the same <!-- not a pin -->
version, unless marked read. P1, P5 and P16 ran again against 26.10.0, P5
and P16 against 26.11.0, and P4, P5 and P16 against 26.12.0. The numbers
are IDs, kept from the research behind the ledger so that a reference
elsewhere stays right. The gaps are deliberate.

| | Pitfall | What happens | What to do |
|---|---|---|---|
| P1 | Two split rules match one purchase | its lines come out wrong: with a 50/50 rule and a `#split70` rule both matching -100.00, the lines were 0.00 and -30.00, both into the IOU account, and no longer added up to the purchase | keep rules S and G the only split rules. `make household` fails on any other rule that splits into a transfer, and creates neither S nor G beside one |
| P2 | `transfer is false` as a condition | never matches a new or imported transaction, whose transfer is unset until it is saved, so the rule never fires | rule S tests the account instead |
| P3 | A split re-applied, or the amount changed after the split appeared | in the interface, the lines go wrong: -100.00 corrected to -120.00 left -10.00 and -60.00. *Apply actions* on a split transaction adds a 0.00 line and a 0.00 transfer | fix the lines with **Distribute**, or delete and re-enter. Leave split transactions out of *Apply actions* and **Run Rules**. The job never splits a split purchase again |
| P4 | A split's lines edited through the API's `updateTransaction` or `deleteTransaction` | at 26.9.0 the transfer to the IOU account was lost and the wrong line edited, and neither call waited for its own work (actualbudget/actual#9104). 26.11.0 keeps a line's other fields on an edit and waits for it, and 26.12.0 waits for a deletion. Against 26.12.0 an edit changed the line it named and that field alone, its transfer kept, and each call had written when it answered | nothing from 26.12.0. The job still writes only through the awaited batch the interface uses, which runs no rule |
| P5 | A later import of the same amount as a split's line | merged into that line and gone: Actual matches an import to a row of the same account and amount, a week either side, with no import ID, which a split's lines never have (actualbudget/actual#4805, open) | the mirror stamps the lines of every shared purchase, and Up's feed every split line in a fed account before it imports, and the last statement's rows before the cut-over (section 11). Import OFX or QFX, and for CSV, untick **Merge** in the import preview for a matched row that is not the same transaction |
| P11 | Category learning | once three of a merchant's last five purchases are in one category, Actual makes a rule that puts every purchase there in that category, the personal ones too, and they are then split (read in the 26.10.0 source, not run, from 26.11.0 it makes none where a rule naming the payee already sets that category) | disable learning for a merchant you shop at both ways (**Payees**, the merchant, *Disable learning*), and fix a wrong split's lines |
| P12 | Tags in another case, or with punctuation after them | rules and the job match tags in any case, Actual's Tags page lists them apart. No rule takes `#theirs` where a comma, a full stop or a bracket follows it: S leaves the purchase whole for the tag, and G does not see one. The job splits it as G would, at its next run | write `#theirs` in lower case, with a space or nothing after it |
| P14 | Actual's owner sees every budget | an administrator can open any budget on the server (read in the 26.12.0 source) | section 3, Privacy |
| P16 | A category or `#theirs` given after the import | no rule runs on a saved edit, so the purchase stays whole and is not shared | the job splits it at its next run, as S or G would. **Run Rules** on the selected purchase does it at once (P3) |

## 8. When the mirror alerts

`personal-alert@.service` reports that `personal-household.service` failed,
never why (scripts/alert.sh), to `ALERT_URL`, the Pi's own ntfy's `alerts`
topic once the gateway's `make ntfy` has pointed it there. Both partners
should subscribe to it, or only the operator hears that the ledger stopped.
Each phone signs in to `https://ntfy.<domain>` as `reader`, with the
gateway's `NTFY_READER_PASSWORD` (the gateway's docs/01-install.md, Being
told when something fails). It
holds a first failure, which is most often Actual being recreated under the
job by `make update`, reports the second in a row, and then reminds hourly
until a run succeeds. The reason is in the journal, and in what the job
prints when run by hand:

```bash
journalctl -u personal-household -n 30 --no-pager
make mirror DRY_RUN=1
make settle
```

| The job says | Meaning | What to do |
|---|---|---|
| `IOU Bob and IOU Alice disagree by more than any pending settlement explains` | a row in one IOU account the other lacks: a share typed by hand, a row dated before `HOUSEHOLD_SINCE`, an account's starting balance, a transfer to the IOU account that was not a split or a settlement, or a settlement the other side never matched, now more than 21 days old | `make settle` gives the difference. Find a row of that amount in either IOU account that is not a copy (no "<partner> paid:" note) and not a transfer from a split or a settlement, and delete or match it |
| `... holds a settlement from <date> that ... has not matched in 14 days` | one of you has not imported the statement with the other side of a transfer, or the two amounts differ, by a fee say | import it, or correct one side's amount |
| `... holds a settlement ... has not imported yet` (note) | the same, inside the 14 days | nothing yet |
| `... split 2 shared purchases the rules left whole` | purchases categorised or tagged after their import, split as S or G would have | nothing |
| `... has no account named ..., which HOUSEHOLD_<X>_ACCOUNTS lists` | an account was renamed or deleted, so the job looked for missing splits on the others only | correct `HOUSEHOLD_<X>_ACCOUNTS`, then `make household` |
| `... has the account ... closed` | an account `.env` names was closed in Actual | reopen it there, or take it out of `.env` |
| `Actual refused HOUSEHOLD_TOKEN` | the job's session is gone: `actual-bot` was disabled in Actual, or `account.sqlite` came back from an older backup | `make household` makes it again. Disabled, enable it in Actual's **User Directory** first (section 3, The job's access) |
| `no budget named "..." is open to the bot` | the budget was renamed, or its owner took the job's access away | correct `HOUSEHOLD_<X>_BUDGET`, then `make household`, which gives the access back |
| `Actual has no owner yet` | nobody has signed in to Actual | the owner signs in first, at the address it names (section 3, Privacy), then `make household` |
| `the budget "..." waits until ... has signed in to Actual once` | `HOUSEHOLD_<X>_USER` names an account Actual has not made yet | that partner signs in once, or correct the name, then `make household` |
| `the job still owns ...` | a budget the job made was never handed over: a run stopped first | `make household` |
| `actual-bot is disabled in Actual's User Directory` | someone took the job's access away | enable it there, if that was not meant |
| `cannot open the budget "...": ... encrypted` | its owner turned on end-to-end encryption | set `HOUSEHOLD_<X>_E2E_PASSWORD`, or turn it off (section 3, Privacy) |
| `... has no open, on-budget account IOU ...` or `... has no category group Shared` | the account or group was renamed, closed or deleted, or a partner was renamed in `.env` | `make household`, which gives a renamed IOU account its name and reports what is in its way |
| `... holds its shares in the account ..., and IOU ... is another beside it` | the IOU account was renamed, and another made in its name. Nothing is split or copied: read from the new one, every share would seem gone, and its copy be deleted | close the new one in Actual, which deletes it while it is empty, then `make household` |
| `another run has held ... household.lock` | a run by hand outlasted the five-minute wait, or one is stuck | `../tools/stack.sh . podman ps` for a `personal-household-run-*` container |
| `this run was held up, and another has taken its lock: ...` | the run stood still for over two minutes, as when the VM is paused, and the next one took over | nothing: the other run does its work |
| `personal-actual is exited` (or `starting`, `unhealthy`) | Actual is down. The job never starts it | `make up` |
| `... shares changed during this run` (note) | someone edited the payer's budget mid-run | nothing: the next run copies it |

What Up's feed says when it fails, and what to do, is in section 11, and
the rent book's in section 13.

## 9. Upgrading in lockstep

The job runs Actual's own budget engine through `@actual-app/api`, which must
be the server's exact version: one release apart, it can refuse the server's
migrations. Three pins therefore move together: the server's image in
`stacks/budget.yaml`, the API in `tools/household/package.json` with its
`package-lock.json`, and the job's tag, `personal-household:<version>`, in
`stacks/budget.yaml`. `make check-tags` fails when they differ. To move them:

1. Read Actual's release notes for the new version.
2. In `tools/household`, `npm install --save-exact @actual-app/api@<version>`,
   which rewrites both files. On a machine without Node 26, run it in
   `node:26.15.1-alpine` with the directory mounted. Then `npm update`,
   which moves each package beneath the API only as far as the range
   declared for it allows, and read `git diff package-lock.json`: nothing
   else should move. The lock is kept once step 4 passes.
3. Set both tags in `stacks/budget.yaml`.
4. `cargo build --release` in `tools/up-fetch`, then
   `cd tools/household && npm ci && npm test`, which starts a throwaway
   server at the new version and runs every step of this document against
   it (`tools/household/README.md`). Should a release run rules on a saved
   edit, its step "the edit runs no rule" fails: the job's own splits are
   then redundant, and harmless, as it leaves a split purchase alone.
5. On the VM: `make update`, `make household`, `make household-check`,
   `make mirror DRY_RUN=1`, then `make mirror`.

Going back a release is the same steps with the older version, and one more.
Each release may add a migration to the budgets' own databases, and an older
API refuses a copy a newer one has migrated: after 26.10.0, the 26.9.0 API
failed with `out-of-sync-migrations` on the job's copy and opened the same
budget from a fresh directory (run on 2026-10-10). So run
`sudo systemctl stop personal-household.timer`, remove
`CONFIG_ROOT/household/budgets` (which no backup holds) and start the timer
again. The next run downloads both budgets by name. A browser keeps a copy
of its own, which may need the same: close it and open it again from the
server (not run). The server's own data, `CONFIG_ROOT/actual`, went back to
26.9.0 as it was.

Going back past 26.12.0 needs one more. Its two migrations of the server's
own database, the first since 26.4.0, add three tables for its API keys, and
26.11.0 then refuses to start: `Missing migration file:
1793059200000-create-api-keys.js`. Undo them as their own `down()` would,
with Actual stopped (`../tools/stack.sh . down actual`): drop the tables
`api_key_permissions`, `api_key_budgets` and `api_keys` from
`CONFIG_ROOT/actual/server-files/account.sqlite`, then take the two entries,
`1793059200000-create-api-keys.js` and
`1794182400000-api-key-permissions.js`, out of `CONFIG_ROOT/actual/.migrate`
and set its `lastRun` to the entry now last, editing both files in place so
that each keeps its owner. Each partner's API keys go with them. Run over
26.12.0's data, as root (docs/records.md): 26.11.0 then started, the files
kept their owner and mode, and 26.12.0 after it applied both again.

The base image, `node:26.15.1-alpine`, is held at Node 26 in
`scripts/check-tags.sh`: the job is built and tested on it, an LTS line from
2026-10-28, in maintenance from 2027-10-20 and supported until 2029-04-30,
and the API at 26.12.0, and better-sqlite3 13 beneath it, need 22 or later.
A move to a new line builds the image on it and runs step 4's tests from
source and through that image first (`tools/household/README.md`), as the
move from Node 24 did on 2026-10-30. The next even line becomes an LTS line
a year after Node 26 did. An odd line never is one.

## 10. Other ways to do it

Decided on 2026-10-09. Each of these can replace the mirror later without
losing anything: the budgets stay the household's either way.

| | One pooled budget | Personal budgets, no code | **Personal budgets and the mirror** (this) | Spliit beside Actual | SplitPro | Actual feeding IHateMoney |
|---|---|---|---|---|---|---|
| Double entry | none | each types their share of the other's purchases | **none** | every shared purchase twice | twice | none |
| One "owed" number | not needed: the money is pooled | yes, in each budget | **yes, in both budgets, checked to agree** | yes, in Spliit | yes | yes, in IHateMoney |
| Privacy of personal spending | none | good, but for Actual's owner | good, but the job and Actual's owner read both | good | good | good |
| Moving parts | Actual | Actual | Actual and this job | two more containers | two more, one a special Postgres | one more, and a job |
| Upgrade risk | low | low | the API must track the server | low | its 1 to 2 move needed a migration | IHateMoney's API is stable |
| The partner uses | Actual | Actual | Actual | Spliit's page, no account | SplitPro, with single sign-on | IHateMoney's dated page |
| Fits Australian banks | yes | yes | yes | yes | its bank import is Plaid, which has no Australian banks | yes |

- **No code.** `HOUSEHOLD_MIRROR=false` and `make reload` stop the timer. The
  model stays, and each of you enters your share of the other's purchases in
  your IOU account by hand, with its category. Rules S and G then split only
  what is categorised at its import. **Run Rules** splits the rest.
  `make settle` still says whether the two agree.
- **Spliit** (`ghcr.io/spliit-app/spliit`), a split-expense page with no
  accounts, which must sit behind the gateway's forward authentication: for a
  partner who will not use Actual. Rule S keeps your own budget right. The
  two "owed" numbers are then reconciled by hand.
- **SplitPro** signs in through Authentik and sends push notifications, but
  needs its own Postgres with pg_cron, and its bank import cannot reach an
  Australian bank.
- **IHateMoney** has the one documented API of the three, so a job could
  feed it from Actual, at the cost of a shared-password page.

## 11. Up's feed

For a partner who banks with Up, the job can read their transactions from
Up's own API instead of a statement they download, and import them into
their own budget before every mirror run. CommBank and ANZ offer a household
no such API. docs/plans/bank-feeds.md weighs open banking for them.

**Two containers, by what each holds.** `up-fetch`, a Rust binary alone
in an image of its own (`tools/up-fetch`), runs on `personal_direct`, which
reaches the internet and nothing at home, Actual included. It holds each fed
partner's Up token and nothing of Actual's. It
asks `api.up.com.au`, with GET requests alone, for the accounts that partner
names. It fetches their settled transactions from the last 30 days (once a
day the last 90, never before the partner's cut-over date) and every hold,
for the balance check below. After more than 60 days without a read, as when
a token was revoked for a season, it starts 30 days before the last one, so
that nothing is left out. It writes one file per partner to
`CONFIG_ROOT/household/feeds/<A|B>`, mode 0600, and mounts nothing else.
Then the job, on `personal_apps`, with Actual's token and no Up token,
imports what the files hold into each partner's budget and deletes them.
`scripts/household.sh` runs the two in that order for `make feeds` and for
every mirror run while `HOUSEHOLD_UP=true`. The mirror then splits and
copies what the feed brought, in the same run.

**What lands in your budget.** A row per settled Up transaction, imported as
a statement's would be, so your own rules and rules S, G and T run on it:

| Field | From Up |
|---|---|
| Date | the day it was paid, where you live (`TZ`), not the day it settled |
| Amount | in Australian dollars, as Up charged it |
| Payee | Up's name for the merchant or person, as Up writes it |
| Import payee, which rule T reads | the merchant's own text, or that name, then a payment's message, where a settlement's reference is |
| Notes | your note in Up, a payment's message, a foreign purchase's amount in its currency, and Up's category as a tag such as `#up-groceries` (`HOUSEHOLD_UP_TAGS`) |
| Category | none: yours, or your rules', as for a statement |
| Cleared | yes |

- **Settled alone.** A hold often settles at another amount, fuel, a hotel
  or a foreign purchase, and Actual keeps a row's first amount at a later
  import. Split by then, the lines would no longer add up (P3). A purchase
  appears once Up settles it, usually within a day or two.
- **Each once.** A row whose Up ID the budget holds is never imported
  again, even deleted or moved to another account: delete one and it stays
  deleted. Edit an imported row freely. The feed never writes to it again,
  but to join a transfer, below.
- **Typed first.** A purchase you typed by hand before Up settled it, at the
  same amount within a week, is taken as Up's: it gains Up's ID and is
  cleared, keeps what you typed, and is not doubled.
- **Your last statement's rows stay as they are.** A CSV file gives a row no
  import ID, and Actual takes a new purchase for such a row of the same
  amount up to a week before it. Each one dated before the cut-over that a
  purchase could be taken for is given an ID of its own first.
- **Transfers between your fed accounts**, Round Ups included, are one
  transfer each in Actual, both sides carrying Up's IDs. A side that came in
  before the other account was fed is joined to its other side, and loses
  any category you gave it: a transfer between two accounts on budget has
  none. One you split, deleted or made a transfer yourself is left as it is.
- **Cashback** is a row of its own, paid in beside the purchase.
- **Split lines** in a fed account are given an import ID before each
  import, as the mirror gives those of shares, so that no new purchase
  vanishes into one (P5).
- **Settling up from Up**: type the agreed reference in the payment's
  message. Up keeps it there, and rule T finds it.
- An account you do not list is never read.

**Setting it up**, for each partner fed:

1. In the Up app, under Data sharing, make a personal access token. It moves
   no money. Besides reading, it can change a transaction's category and tags
   in Up, and Up's webhooks, which the feed, sending GET requests alone, never
   asks.
2. `.env`. `make validate` checks each value, and a partner is fed with all
   three of theirs or none, or gives a token alone to read 2Up (section 12).

| Variable | Example | What it is |
|---|---|---|
| `HOUSEHOLD_UP` | `true` | fetch and import before every mirror run. `make feeds` runs it whatever this says |
| `HOUSEHOLD_UP_TAGS` | `true` | Up's category as a tag in the notes. It chooses no category of yours |
| `HOUSEHOLD_A_UP_TOKEN` | `up:yeah:...` | A's token, from step 1 |
| `HOUSEHOLD_A_UP_ACCOUNTS` | `Spending=Up Everyday,Bills=Up Bills` | `Up name=Actual name`, comma-separated: each Up account by its name in the app, and the account in A's budget it feeds. Never an IOU account |
| `HOUSEHOLD_A_UP_SINCE` | `2026-11-01` | the cut-over: the day after the last Up statement A imported by hand. Nothing dated earlier is read or imported |
| `HOUSEHOLD_B_UP_...` | | the same three for B |

3. `make household`, which builds `up-fetch`'s image beside the job's, and
   makes each account the maps name where the budget lacks it, on budget
   and empty.
4. `make feeds DRY_RUN=1`: it fetches, then says for each account how many
   transactions it would add and how many it would match to rows already
   there, imports nothing and leaves the files for the next run. A transfer
   between two fed accounts counts as two additions here. The run itself
   matches the second side. Then `make feeds`.
5. `HOUSEHOLD_UP=true`. The timer's next mirror run fetches first. No
   `make reload` is needed.

A purchase dated before the cut-over that settled after your last statement
was downloaded is in neither: type it by hand. The balance check finds it.

**The starting balance.** A fed account that holds nothing yet, as one
`make household` made, is given a `Starting Balance` row, in `Starting
Balances`, the day before the cut-over: Up's settled balance less what the
feed brings from the cut-over on, so that its balance agrees with Up's from
the first import. Only from a file that reaches back to the cut-over, as the
first run's does while the cut-over is within the last 90 days. Otherwise
the run notes the account, for you to give it one in Actual. An account with
rows already, imported by hand, is never given one.

**The balance check.** After each import, the job compares every fed account's
balance in Actual with Up's, less what Up holds, and notes each account where
they differ, never by how much. A transaction is then missing, deleted or from
before the cut-over and never typed in. Otherwise it is doubled, typed by hand
and not matched, or it is in Actual and not in Up. `make feeds` shows it at
once.

**When it fails.** Each partner is fetched and imported apart: one failing
leaves the other's to finish, and the mirror runs all the same on what earlier
fetches brought. A failure fails the run, which alerts as in section 8. While
the timer runs the feed, `make smoke` fails when a partner's last fetch is
more than six hours old or a file has waited a day.

| The run says | Meaning | What to do |
|---|---|---|
| `Up refused HOUSEHOLD_<X>_UP_TOKEN` | the token was revoked, or mistyped | step 1 again, and the new token in `.env` |
| `Up did not answer for ...: the next run tries again` (note) | Up was out of reach for one run | nothing |
| `Up has not answered for ... since ...` | out of reach for two hours or more | Up's own status, and the VM's internet |
| `...'s Up has no account named ...: its accounts are ...` | an account renamed in the Up app | correct `HOUSEHOLD_<X>_UP_ACCOUNTS` |
| `...'s Up has two accounts named ...` | two Up accounts share a name | rename one in the app |
| `Up's ... is already in the account ..., not ...` | the Actual account was renamed, or `.env` names another's. Nothing is imported, as every transaction would come in a second time. The files wait | give the account the name `.env` has for it, after closing an empty one of that name, or correct `HOUSEHOLD_<X>_UP_ACCOUNTS`, and `HOUSEHOLD_<X>_ACCOUNTS` where that lists it too |
| `... leaves out ..., which Up's feed filled` (`make household`) | the same, met before an empty account is made in the missing name | the same. If they are two accounts, make the new one in Actual, on budget |
| `the budget "..." has no account ... for Up's ...` | an account new to `.env`, or deleted in Actual. The files wait | `make household` makes it |
| `the budget "..." has the account ..., for Up's ..., closed` | the account was closed in Actual. The files wait | reopen it there, or take it out of `HOUSEHOLD_<X>_UP_ACCOUNTS` |
| `Up's answer differs from its published API at ...` | Up changed a field the feed reads. Nothing was written | `up-fetch` needs changing, in Up's client (`tools/up-fetch/README.md`) |
| `... is not a feed this job reads, at ...` | a file in `CONFIG_ROOT/household/feeds` is not one `up-fetch` wrote | delete it. The next fetch reads those days again |
| `... the balance in Actual differs from Up's without its holds` (note) | the balance check, above | find the transaction |
| `... no longer in HOUSEHOLD_<X>_UP_ACCOUNTS: left out` (note) | an account taken out of `.env` while its files waited | nothing |

**Revoking and stopping.** Revoke a token in the Up app at any time. The
next run then fails, naming it. Empty a partner's three values to stop
feeding them. What was imported stays.

**What it trusts.** `up-fetch` can read the fed partners' Up transactions,
and reach the internet with them, but holds no way into Actual and mounts the
feeds folder alone. Its image holds the binary alone: no shell, no package
manager and none of the job's code. The job, which holds Actual's token,
reaches no internet. `make validate` holds the two apart: the images,
networks, mounts and which secrets each is given. The tokens live in `.env`,
mode 0600, with the job's own. Neither container prints one, nor any amount
or payee. Up calls its API beta, for personal use: `up-fetch` checks every
field it reads against the published API, and fails naming the field, never
its value, if one changes. Tested end to end against a stand-in for Up's API
and actual-server 26.10.0 to 26.12.0 (`tools/household/README.md`). <!-- not a pin -->

## 12. The joint budget and 2Up

A joint account that both of you spend from, such as Up's 2Up, is neither
partner's alone, so it has a budget of its own, the joint budget, owned by
one of you and open to the other and the job. Up's feed fills it once for
both of you, and each partner's own budget sees only what they moved in.

**What lands where.**

| In Up | The joint budget | Your own budget |
|---|---|---|
| You move money into 2Up from an account of yours | income from you: your name as payee, in `Contributions` | spending, in `Joint`'s category, `2Up` unless `HOUSEHOLD_JOINT_CATEGORY` names another |
| You move money back out of 2Up | the same, negative | the same category, as money back |
| A purchase from 2Up | the purchase, with who made it in its notes, such as `by Alice` | nothing |

- **The IOU ledger is untouched.** The mirror reads the two partners'
  budgets alone, and what each of you puts in is how you share what 2Up
  pays, as for any joint account (section 4).
- **The feed's rules apply as in section 11**: settled transactions alone,
  each once, Up's categories as tags, the balance check, and a starting
  balance for the account the day before its cut-over.
- **Either token reads it.** Up lists 2Up for each of you, as a joint
  account. The feed reads it once, with A's token, or B's if A's is
  refused or does not list it, so one revoked token holds nothing up. A
  partner whose own accounts are not fed can give their token alone.
- **Who moved money in** is told by the account it came from, which only
  that partner's own token lists. The feed remembers what each token last
  listed, for the days one is refused. With one partner's token alone, the
  other's contributions arrive without a category, under Up's description:
  give them `Contributions` by hand. A new token's first run waits for Up to
  answer it before 2Up is read at all, as a contribution is imported once.

**Setting it up.**

1. `.env`. `make validate` checks each value.

| Variable | Example | What it is |
|---|---|---|
| `HOUSEHOLD_JOINT_BUDGET` | `Household` | the joint budget, by name. Empty keeps none |
| `HOUSEHOLD_JOINT_OWNER` | `A` | the partner who owns it, A or B. The other may open it too |
| `HOUSEHOLD_JOINT_CATEGORY` | `2Up` | the category, in the group `Joint` in each partner's own budget, for what they move in |
| `HOUSEHOLD_JOINT_UP_ACCOUNTS` | `2Up Spending=2Up` | `Up name=Actual name`, as in section 11: the joint account by its name in the Up app, and the account in the joint budget it feeds |
| `HOUSEHOLD_JOINT_UP_SINCE` | `2026-11-01` | its cut-over, as in section 11 |

2. `make household`. It makes the joint budget, if Actual has none of that
   name, for its owner, once both of you have signed in, and opens it to
   the other and the job. It makes its account, and the income category
   `Contributions`, and the category for 2Up in each of your own budgets.
3. `make feeds DRY_RUN=1`, then `make feeds`, as in section 11.

| The run says | Meaning | What to do |
|---|---|---|
| `No Up token read the joint accounts (HOUSEHOLD_JOINT_UP_ACCOUNTS): ...` | neither token lists it as a joint account. Each token's reason follows | a token renewed, or the name corrected |
| `...'s Up has 2Up Spending, but not as a joint account` | that name is an account of the partner's alone | correct `HOUSEHOLD_JOINT_UP_ACCOUNTS` |
| `... has no Contributions or Joint's 2Up category, so what lands there comes in uncategorised` (note) | the category was renamed or deleted | `make household` |
| `the joint budget's ...: the balance in Actual differs from Up's without its holds` (note) | the balance check, as in section 11 | find the transaction |

Tested end to end against a stand-in for Up's API and actual-server 26.12.0
(`tools/household/test/setup.test.mjs`): both of you moving money in, a
purchase by each, a hold, the starting balances, a second run that changes
nothing, one token revoked and the other reading 2Up, whose owner's money
still goes in under their name, and an account of one partner's own named as
the joint one. How Up names the other partner's own account on a 2Up
transfer, read with one partner's token, is the stand-in's assumption, not
read from Up (docs/gaps.md).

## 13. Rent

For a household that rents, the job keeps where rent stands, from the
landlord's last statement and each payment made since. It finds each
payment in the budget rent is paid from by the reference the landlord gave,
wherever a bank's file or Up's feed leaves it. Each morning it keeps:

- **The schedule `Rent due`**, once, on the first day rent is not paid for,
  at the usual payment, to the payee and from the account of the latest
  payment. Actual shows it as upcoming in the week before that day, due on
  it and missed after it. A payment Actual links to it shows it paid, and
  the next run moves it on.
- **The dashboard page `Rent`**, with two cards. The overview says how far
  rent is paid, what is owed to today and to the end of the week, the usual
  payment, the last payment and the last 12 months' payments, then the ways
  to catch up while rent is behind. The history lists the statement and each
  charge and payment since, newest first, with what was owed after each and
  how far rent was then paid.
- **The day's notices**, which `scripts/rent.sh` sends to
  `HOUSEHOLD_ALERT_URL`, or `ALERT_URL` while it is empty, each once.

The job owns both cards, and the next run puts back any edit to either. A
card of your own on the page is left alone.

**How it counts.** Rent is charged a week ahead, on one weekday, and a
payment pays the oldest rent first. So the balance alone says how far rent
is paid, and a day part paid counts as paid, as a landlord's statement
counts it. With $455.00 a week charged on Mondays, $1,105.00 owed on the
statement of Monday 9 March 2026 is 17 days unpaid before Monday 16 March:
rent is paid to Thursday 26 February, 11 days behind. A payment of $910.00
on Thursday 12 March then pays it to that day. The usual payment is the
rent for the days between payments, here $910.00 a fortnight. A payment of
another amount leaves the account short, or ahead, by the difference, which
the overview and the payment's notice name. Neither says so of one that
makes up what was behind: one above the usual payment, or one of just what
was owed.

**Setting it up.**

1. From the landlord's latest statement: the reference for rent, the
   statement's date, what the rent account owed on it and the weekly rent.
   A second account at the same landlord, such as parking, has a reference
   and a balance of its own.
2. `.env`. `make validate` checks each value.

| Variable | Example | What it is |
|---|---|---|
| `HOUSEHOLD_RENT` | `true` | install `personal-rent.timer`. `make rent` runs whatever this says |
| `HOUSEHOLD_RENT_BUDGET` | `A` | the budget rent is paid from: `A`, `B` or `JOINT` |
| `HOUSEHOLD_RENT_REFERENCE` | `RENT4711` | the landlord's reference for rent, at least 4 characters, found in any case anywhere in a payment's imported payee or notes |
| `HOUSEHOLD_RENT_STATEMENT` | `2026-03-09` | the statement's date |
| `HOUSEHOLD_RENT_OWING` | `1105.00` | what the rent account owed on it, negative in credit |
| `HOUSEHOLD_RENT_WEEKLY` | `455.00` | the rent for a week |
| `HOUSEHOLD_RENT_CHARGE_DAY` | `Monday` | the weekday it is charged on |
| `HOUSEHOLD_RENT_EVERY` | `14` | the days between payments: 7, 14, 21 or 28 |
| `HOUSEHOLD_RENT_REMIND` | `2` | how many days before a payment is due the first reminder comes |
| `HOUSEHOLD_RENT_FUNDS` | `Rent Saver` | the accounts rent is paid from, comma-separated, held against the usual payment. Empty, the latest payment's |
| `HOUSEHOLD_RENT_ALERT_AMOUNTS` | `false` | whether a notice may carry an amount and an account's name |
| `HOUSEHOLD_RENT_OTHER_REFERENCE` | `RENT4711NR` | the second account's reference. Empty keeps none |
| `HOUSEHOLD_RENT_OTHER_OWING` | `120.00` | what it owed on the same statement |
| `HOUSEHOLD_RENT_OTHER_WEEKLY` | `20.00` | its weekly charge, if it has one |

3. `make rent DRY_RUN=1`. It builds the job's image first, as
   `make household` does, so one from before the rent book is replaced.
   Then it prints the book, amounts and all, and says what it would change
   in Actual. The history's first row is the statement: it should say rent
   was paid to the day the statement says. A day apart means the charge day
   or the balance is not the statement's. Then `make rent`, which makes the
   schedule and the page.
4. `make reload`, which installs `personal-rent.timer`.

**Paying.** Type the reference on every payment: in a bank transfer's
description or reference, or in an Up payment's message, which the feed
keeps. A payment without it is not counted, so rent reads further behind
than it is. A transfer between your own accounts is never counted, whatever
it carries.

- **Pay the usual payment**, which the overview names, so the account
  does not drift.
- **A repeating payment** set up in your bank's app, at the usual payment
  and with the reference, pays on time without anyone remembering.
- **A saver for rent**, fed by Up's feed or your statements: name it in
  `HOUSEHOLD_RENT_FUNDS`, and the overview and a notice say when it holds
  less than the next payment.
- **With Up's feed** (`HOUSEHOLD_UP=true`, section 11), each run fetches
  first, so a payment counts the morning after Up settles it.
- **A day apart.** A payment counts from the day your bank dates it. The
  landlord may receive it a business day later, so the book can read a day
  ahead of the landlord's.
- **A payment sent back** still counts, as the book never takes money in for
  a payment undone. Add its amount to `HOUSEHOLD_RENT_OWING`, so that the
  two cancel, until a statement shows the return. Then set both values from
  that one.

**The notices.** `personal-rent.timer` runs the book each morning between
08:15 and 08:30 in `TZ`. Then `scripts/rent.sh` sends each of the day's
notices it has not sent before to `HOUSEHOLD_ALERT_URL`, the Pi's own
ntfy's `household` topic, or to `ALERT_URL` while it is empty. Subscribe
both phones to that topic, as in section 8.

| Notice | When | ntfy priority |
|---|---|---|
| `Rent due Wed 18 Mar` | once, `HOUSEHOLD_RENT_REMIND` days before the next payment is due | default |
| `Rent due tomorrow` | once, the day before | high |
| `Rent due today` | once, on the day | high |
| `Rent 3 days behind` | each morning from two days behind | default, high from 7 days, urgent from 14 |
| `Rent payment in` | once for each payment dated in the last week, with how far rent is now paid | default |
| `Rent: funds low` | once for each payment due, from its first reminder on, while the funds hold less than the usual payment | high |
| `Non-rent account owing` | once a week while the second account owes | default |

A notice names amounts and the account rent is paid from only when it goes
to the household's own ntfy, a URL under `DOMAIN`, which keeps them in the
house. To another service's URL, such as ntfy.sh, it names neither, and the
cards in Actual hold them. `HOUSEHOLD_RENT_ALERT_AMOUNTS` overrides that:
`true` sends them to any URL, and `false` to none, as a notice shows on a
locked phone. `scripts/rent.sh` sends only from a `rent.json` the job wrote
that day, and keeps the key of each notice it sent in
`/var/lib/personal-rent/sent.json` for 400 days.

**A new statement.** Set `HOUSEHOLD_RENT_STATEMENT` and
`HOUSEHOLD_RENT_OWING` from each one. When the rent changes, set
`HOUSEHOLD_RENT_WEEKLY` too, from the first statement that charges the new
rent. Payments dated on or before the statement's day are in its balance,
and those after it are counted. The next run reads `.env`, so no
`make reload` is needed. Once the statement is 120 days old, each run
notes it.

A payment made just before the statement may have reached the landlord just
after it, and the statement then does not list it. Take its amount off
`HOUSEHOLD_RENT_OWING`, or the book counts it nowhere. `make rent DRY_RUN=1`
names each payment dated in the 4 days up to the statement, so that you can
look for it there.

**When it fails.** A failed run alerts as in section 8, every time, as the
timer runs daily. The reason is in
`journalctl -u personal-rent -n 30 --no-pager` and in `make rent DRY_RUN=1`.

| The run says | Meaning | What to do |
|---|---|---|
| `rent needs HOUSEHOLD_RENT_... in .env` | a value the book needs is empty | set it from the statement |
| `HOUSEHOLD_RENT_STATEMENT=... is after today, ...` | the date was typed wrong | correct it |
| `no payment in the budget "..." carries HOUSEHOLD_RENT_REFERENCE since ...` (note) | the reference is wrong, the payments do not carry it or rent is paid from another budget | find a payment in Actual and read its notes and imported payee |
| `the schedule Rent due repeats, so it is the household's own and not the job's: ...` | a repeating schedule of yours has the job's name | rename yours. The next run makes the job's |
| `the rent budget has no open account named ..., which HOUSEHOLD_RENT_FUNDS lists` | an account was renamed or closed. The page is written all the same | correct `HOUSEHOLD_RENT_FUNDS` |
| `the statement is ... days old: ...` (note) | 120 days or more since the statement | set both values from the next one |
| `the payment of ... is taken as in the statement's balance: ...` (note) | it is dated on the statement's day or in the 4 days before it, and may have reached the landlord later | nothing if the statement lists it. Otherwise take its amount off `HOUSEHOLD_RENT_OWING`, or `HOUSEHOLD_RENT_OTHER_OWING` for the second account |
| `rent.json is not today's, so no rent notice is sent: ...` (note) | the job failed before writing it | the journal says why |
| `the URL did not take a rent notice: curl ended ..., with the answer ...` | ntfy refused it or was out of reach. An answer of 401 or 403 is a password changed on the Pi and not yet carried here | check the URL. Carry the gateway's values again with `make env-import` (docs/02-install.md, section 3). The next run sends that day's notices |
| `rent.json holds a notice this script does not send: ...` | the job's image and `scripts/notices.py` are from different commits | `make household`, which builds the job from this checkout |

**What it holds.** The book reads the budget rent is paid from with the
job's own access (section 3) and writes there the schedule and the page
alone, never a transaction. `CONFIG_ROOT/household/rent.json`, mode 0600,
holds the day's notices and how far rent is paid. `scripts/notices.py`,
which `scripts/rent.sh` runs, reads it as root through no link
(`../tools/nofollow.py`) and gives each notice to curl on its standard
input, never as an argument. Neither prints an amount or a payee, as the
timer's journal keeps every line. `make rent` prints the book to the
terminal that ran it. Tested end to end against actual-server 26.12.0
(`tools/household/test/rent.test.mjs`), and the sender against a stand-in
for ntfy (`../tests/notices.sh`). It has not run on the VM (docs/gaps.md,
item 53).

## 14. Bills

Every bill you schedule in Actual, under **Schedules**, is a reminder on
both phones and an event in their calendars. Each morning the job reads the
schedules of the budgets `HOUSEHOLD_BILLS_BUDGETS` names and changes nothing
in Actual. A bill is a schedule that pays money out to a payee. A transfer
between a budget's own accounts is not a bill, nor is money in, though both
count toward what an account will hold on the days ahead.

- **Due.** A notice `HOUSEHOLD_BILLS_REMIND` days before each payment, one
  the day before and one on the day, each once. None comes for a day already
  paid.
- **Not paid.** Once a bill is 3 days past its date with no payment linked
  to it, a notice says so, once. Actual links an imported payment that
  matches the schedule's payee, account, amount and date, and the
  schedule's page links one by hand.
- **Funds low.** Before a payment is taken, the job counts what the account
  paying it holds today, less every bill and transfer due out of it by
  then, plus what is due into it before that day. Should that fall below
  nothing, one notice names the first such day and every payment due on
  it, `HOUSEHOLD_BILLS_REMIND` days ahead, as the bills' own come.
- **The calendar.** Each payment from a month ago to a year ahead, as a
  day's event named for the bill and its amount, which a phone keeps in a
  calendar of its own named `Bills`.

Rent's schedule, `Rent due`, is in the calendar and counts toward the funds,
and its notices are the rent book's (section 13).

**Setting it up.**

1. In Actual, a schedule for each bill, with its payee, the account it is
   paid from and its amount: `is approximately` for a bill that varies a
   little, or `is between` for one that varies more. A schedule's own name
   is what the notices and the calendar call it, or its payee's name where
   it has none. For a bill taken at the month's end, **Add specific days**,
   then **Last** and **Day**: one that repeats on the 29th, 30th or 31st
   has no date in a month without that day.
2. `.env`. `make validate` checks each value.

| Variable | Example | What it is |
|---|---|---|
| `HOUSEHOLD_BILLS` | `true` | install `personal-bills.timer`. `make bills` runs whatever this says |
| `HOUSEHOLD_BILLS_BUDGETS` | `JOINT` | the budgets whose schedules are the bills, comma-separated: `A`, `B` or `JOINT`. Empty, `JOINT` while the joint budget is set, else `A` |
| `HOUSEHOLD_BILLS_REMIND` | `2` | how many days before a bill is due its first notice comes, from 0, the day's own notice alone, to 14 |
| `HOUSEHOLD_BILLS_CREDIT` | `Card` | the accounts a credit limit covers, by name, comma-separated, never told of as short |
| `HOUSEHOLD_BILLS_ALERT_AMOUNTS` | `false` | whether a notice may carry an amount and an account's name |
| `HOUSEHOLD_BILLS_CALENDAR_TOKEN` | | the calendar's secret address, which `make reload` generates while the profile `bills` is on |

3. `make bills DRY_RUN=1`. It builds the job's image first, as
   `make household` does, then prints each bill due in the next month,
   each past its date with no payment linked and each account that may be
   short, and writes nothing. Then `make bills`, which writes the day's
   notices and the calendar.
4. `bills` in `COMPOSE_PROFILES`, for the calendar, then `make reload`,
   which installs `personal-bills.timer`, generates the calendar's address
   and starts the service that serves it.
5. `make bills-calendar` prints the address. On each phone, at home or on
   the VPN: on an iPhone, **Settings**, **Calendar**, **Calendar Accounts**,
   **Add Account**, **Other**, **Add Subscribed Calendar**, then the address.
   On Android, the app ICSx⁵, which adds it to the phone's own calendar.

A budget of one partner's alone belongs in `HOUSEHOLD_BILLS_BUDGETS` only
if both agree, as the notices go to a topic both phones read.

**The notices.** `personal-bills.timer` reads the bills each morning between
07:45 and 08:00 in `TZ`, ahead of the rent book. Then `scripts/bills.sh`
sends each of the day's notices it has not sent before to
`HOUSEHOLD_ALERT_URL`, or to `ALERT_URL` while it is empty, as rent's are.

| Notice | When | ntfy priority |
|---|---|---|
| `Power due Wed 18 Mar` | once, `HOUSEHOLD_BILLS_REMIND` days before each payment | default |
| `Power due tomorrow` | once, the day before | default |
| `Power due today` | once, on the day | default |
| `Internet not paid` | once, from 3 days after its date while no payment is linked, until a month after it | high |
| `Funds low for Power` | once for each account and day it may be short, from `HOUSEHOLD_BILLS_REMIND` days before | high |

A notice's title carries a bill's name in plain letters alone, accents
dropped, as a notice's header must. A name with anything else is
`A bill` there, and whole in the notice's text. Amounts and an account's
name follow `HOUSEHOLD_BILLS_ALERT_AMOUNTS` as rent's follow
`HOUSEHOLD_RENT_ALERT_AMOUNTS`: by default, only to the household's own
ntfy. `scripts/bills.sh` sends only from a `bills.json` the job wrote that
day, and keeps the key of each notice it sent in
`/var/lib/personal-bills/sent.json` for 400 days.

**The calendar.** The service `bills` serves `calendar/bills.ics`, which
each run writes, at `https://bills.<DOMAIN>/<token>/bills.ics`. It holds
each bill's name, amount and account, so its address is its credential,
as any calendar shared by address is, and the Pi answers it on the LAN and
the VPN alone. Every other path on that host, a mistyped address among
them, gets the Pi's own 418, and none is logged. A phone asks for it every
few hours. While the server sleeps
in its quiet hours, a phone's request fails and it keeps the events it has,
and the request never wakes the server. A lost phone, or anyone else who
has had the address: empty `HOUSEHOLD_BILLS_CALENDAR_TOKEN`, `make reload`,
then subscribe each phone again from `make bills-calendar`.

**When it fails.** A failed run alerts as in section 8, every time, as the
timer runs daily. The reason is in
`journalctl -u personal-bills -n 30 --no-pager` and in
`make bills DRY_RUN=1`.

| The run says | Meaning | What to do |
|---|---|---|
| `... schedules in the budget "..." have an amount or a date the job cannot read whole` (note) | a schedule's amount or date is of a kind the job does not read | `make bills` shows what it made of each. Edit the schedule in Actual |
| `... schedules repeat on a day some months lack and have no date in those` (note) | a bill on the 29th, 30th or 31st, or yearly on 29 February, has no notice, event or funds check where there is no such day | `make bills` names each. In Actual, repeat it on the **Last** **Day** of the month, or a yearly one on another day |
| `no budget the bills are read from has an open account named ..., which HOUSEHOLD_BILLS_CREDIT lists` | an account was renamed or closed | correct `HOUSEHOLD_BILLS_CREDIT` |
| `bills.json is not today's, so no bill notice is sent: ...` (note) | the job failed before writing it | the journal says why |
| `the URL did not take a bill notice: curl ended ..., with the answer ...` | as for rent (section 13) | as for rent |
| `bills.json holds a notice this script does not send: ...` | the job's image and `scripts/notices.py` are from different commits | `make household`, which builds the job from this checkout |

**What it holds.** The bills are read with the job's own access (section 3),
and nothing is written to Actual. `CONFIG_ROOT/household/bills.json`, mode
0600, holds the day's notices, and `calendar/bills.ics` beside it the
calendar. The service `bills` runs the job's image with its calendar's
server alone and mounts that folder alone, read only. It holds nothing of
Actual's or Up's. `scripts/notices.py` sends both rent's and the bills'
notices, reads the job's file as root through no link
(`../tools/nofollow.py`) and gives each notice to curl on its standard
input. The job's lines in the journal name no bill and no amount. Tested end
to end against actual-server 26.12.0, with the calendar served from the
job's image (`tools/household/test/bills.test.mjs`), and the sender against
a stand-in for ntfy (`../tests/notices.sh`). It has not run on the VM
(docs/gaps.md, item 54).