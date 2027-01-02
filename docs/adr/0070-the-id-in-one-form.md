# ADR-0070: A provider sends the ID in one form, and an approval can be taken back

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-30 |
| Deciders | The owner, 2026-12-30: a drop-down with the kinds of ID of the country, and with each of them its number and its photo; Pending, Verified and Rejected; the Verified badge only after a successful check; never a pretended one. The owner, 2027-01-01: "Yes" to asking for the first name, the surname and the birth date as soon as the privacy policy says so. Claude Code built it |
| Supersedes | In [ADR-0063](0063-providers-verified-with-an-identity-document-alone.md): the number rule in decision 3 ("4 to 40 characters once spaces, dots, slashes and dashes are dropped"), the kinds of ID it names, and `submit_identity_document` as the only door for a number. In [ADR-0062](0062-providers-verified-by-officer-review-until-a-vendor.md): the kinds in decision 4, and what makes two numbers one in decision 3. The rest of both stands |
| Related | [ADR-0007](0007-encryption-without-pgsodium.md) and [ADR-0018](0018-field-encryption-in-the-database.md) (sealed fields), [ADR-0059](0059-job-alerts-ring-for-every-provider-a-job-reaches.md) (the words on a locked phone), [ADR-0079](0079-an-email-when-an-id-was-decided.md) (the email about a decision), RB-05, RB-08, RB-13, RB-16, risk register R-37 and R-39, migrations `20261230210000` to `20261230210600`, pgTAP `186_id_in_one_form_test.sql` and `187_officer_sees_and_takes_back_test.sql` |

## Context

A provider is verified from the number of an ID and a photo of it (ADR-0063). The two were two steps,
with two forms and two calls, and a button "Submit for review" came after them. Some people stopped in
between, and a number without its photo is something nobody can check.

Staff had the same split on their side. The number left their page once it was decided, so the photo
was then judged without it. And an approval was final: when it turned out to be wrong, or the ID had run
out, nothing led back to a new one.

## Decision

1. **One form, one call.** `submit_identity` takes the kind, the number and the photo in one
   transaction: afterwards both are on file, or neither. Its rules are those of the two older
   functions, moved into helpers that all three call. `submit_identity_document` and
   `submit_kyc_step` stay as they are for the apps that are installed: these send the two halves by
   themselves, in either order.
   - The app and the website show one thing, "Your ID". They ask only for what is missing or was
     refused, and the tap that sends the last piece also hands it over to staff
     (`submit_kyc_for_review`). A country that asks for one half alone keeps the step it has, and so
     does every other step.
   - A form that is sent again after a lost answer is taken once, because it goes out under the same
     key. So does a corrected one, on the website and in the app, until the server has written
     something under that key: of all the forms without an answer it takes one at most, and one that
     arrives late is turned away. When the server says that the key is used, an earlier form is on
     file, and the corrected one follows under a new key and takes its place.
   - Under the old key the server repeats its old answer. A number that got there in silence, was
     refused since and is sent again as it is would get just that, and nobody would look at it. The
     number then stands there refused and not one attempt further than when the form was opened, so
     the form goes out once more under a new key.
   - The website keeps the key while its tab is open, and the app until it is closed. Signing out
     drops it in both.
2. **The kinds are the country's own.** Nigeria takes the NIN, the international passport and the
   driver's licence. Rwanda takes the national ID, the passport, the driver's licence, the card for
   foreign residents and the card for refugees. The lists stand in the country pack, in the order in
   which the form shows them (`config.client.accepted_id_types`). The BVN and the voter's card have
   left Nigeria's list and cannot be sent any more. What is on file under them goes on: its holder
   can add a missing photo, an officer decides it, and an approval stands.
   - The pack may describe a kind in `config.client.id_type_details`: `label`, `number_label`,
     `number_hint`, `keyboard` (`digits` or `text`), `photo` (`required` or `none`) and `photo_hint`,
     each optional, in English. The app and the website use such words in place of their own, so
     that a sentence can change without a new version of the app. A kind they have no words for
     appears only when the pack gives it at least `label` and `number_label`. No migration writes the key
     yet, and `"photo": "none"` has to wait for a server that takes a kind without its photo: today every
     kind needs one.
3. **What a number is.** Spaces and dashes of every kind, dots, slashes and the characters that show
   nothing are dropped, and letters become capitals. What is left is made of A to Z and 0 to 9, or the
   number is refused. A Nigerian NIN or BVN has exactly 11 digits. A number from Rwanda has no set
   length, because the new digital ID has another number than the cards it replaces and its holder may
   show a token in its place; 200 characters are the most that is kept. Every other number has 4 to 40
   characters. An officer compares a number with the photo by reading it, so what reads the same has to
   be the same number.
4. **One identity, one account**, as before, with two things the rule did not know.
   - The person names the country that issued a passport or a driver's licence, and that country
     counts. Every other kind is the one of the account's country.
   - Rwanda numbers the cards of its citizens, of foreign residents and of refugees in one register,
     so these three count as one kind.
   - An approved number cannot be changed by its holder, as before.
   - Whoever changes `private.id_register`, which says which register a kind takes its number from,
     also writes the rows on file again in the same migration. The unique rule goes by a stored
     column, and that keeps what was true on the day its row was written.
5. **First name, surname and birth date, as printed on the ID**, for the officer to compare. They are
   asked only while the switch `kyc.id_details` is on. It starts off. It goes on once the published
   privacy policy names the three, and once it is decided what somebody with a single legal name
   types, because the form wants both names. While it is off, none of the three is kept, also when an
   app sends them. Only the keyed fingerprint by which the server knows a form that is sent again is made
   of everything that was sent, and the record of a request goes after a day. The three are sealed the way
   the number is and stand on the number's own row: whatever takes the number off file takes them too.
   Somebody under 18 is refused.
6. **Ten forms a day** for each person, `submit_identity` and `submit_identity_document` together
   (`limits.id_submissions_per_day`). The day begins at midnight UTC, and a form that is refused does
   not count.
7. **An officer sees the whole ID and decides each half.** Either step answers with everything on file:
   kind, number, country, name, birth date, photo, and how each half stands, also when the other half
   was decided already.
   - The list only opens an ID, it decides nothing. A number is approved only while a photo of it waits
     or is approved. The server refuses anything else, and the page says "No photo yet" in place of a
     button that would be refused. The page also wants the photo to have been on the screen.
   - An ID is opened by a press and by nothing else. Before anything is handed out, the access log gets
     a row for it: one for the number, one for the name with the birth date where they are on file, and
     one for each file of the photo. The reason is `kyc_review`, or `kyc_recheck` when nothing of the ID
     waited for a decision. After 60 seconds all of it leaves the screen.
   - The officer is told when the same number is also on file for another account under another
     country. The page does not say whose it is.
8. **An approval can be taken back** (`reopen_kyc_step`), by whoever may decide the step, with a code
   entered in the last five minutes, for one of four reasons, and never one's own or that of an account
   one has opened for somebody. The call names the approval by the time it was given, so nobody takes
   back a newer one from an old list.
   - It becomes a refusal like any other: the person reads the reason and is asked again, and a number
     goes off file and is free for whoever it belongs to. `audit.log` keeps who had approved it and who
     took it back. `kyc_decided_steps` lists the decisions of the last 90 days, without a number and
     without a file. From `20261231210100` on, the approvals of a provider who is suspended stay in it,
     however old they are, and for 90 days after the suspension has ended.
   - **For work it is the same as a document that ran out.** There is no new work: going online, making
     an offer, the live position and the list of errands all ask for the standing. An errand that is
     paid is finished and confirmed as usual. One that was agreed and is not paid can no longer be paid
     for, and its customer can cancel it at no cost. Money that still arrives from a payment page opened
     before goes back to the customer in full, at once.
   - The last two sentences rest on the payment repair of 2026-12-31 (`20261230130000` and
     `20261230130100`, #300). **It has to be on a server before anybody there uses "Take back this
     approval".** Both migrations come before the one of `reopen_kyc_step`, so a server that knows the
     function has the repair as well.
   - **Whoever is asked for the whole ID has both halves refused**, in one press on the staff page and
     the number first: a half that waits is refused, and one that is approved loses its approval. An app
     before version 1.7 asks for what is refused and for nothing else. With the photo left standing its
     user would send a new number, and the officer would have it beside the photo of the old ID. And the
     ID that follows one that has run out may have another number, which its holder cannot put in the
     place of an approved one.
   - From `20261231210100` on, only a super admin takes back the approval of a number while its provider
     is suspended, because a number that is taken back is free for every account. Everybody else gets
     `ERR_ILLEGAL_TRANSITION` with the detail `suspended`. Nobody takes on work during a suspension, so
     nothing is lost by waiting. The staff page says until when it lasts, shows no button that would be
     refused, and asks a super admin first. The photo can be taken back at any time.
9. **The photo lies in private storage that gives nothing back** (`kyc-docs`): no app and no website can
   read it, not even for the person who sent it. Staff open it through a link that works for 60 seconds
   and is made only after the opening stands in the log. The page gets the picture and never the link,
   and the picture leaves the screen after 60 seconds. Sealed in the database are the number, the name
   and the birth date; what protects the photo is this storage and this one door. By second-hand
   sources, one series of the Nigerian passport shows the NIN on the page with the photo as well [S]
   (`docs/research/country-packs/NG.yaml`). Such a photo is kept and opened in the same way.
10. **"Verified" stands beside a provider's name only while the server says so**
    (`get_provider_card.verified`, true while the standing is `verified`): on an offer, on the
    customer's errand and in the provider's own header. It is a shield with a check mark and the word,
    and it means "Suskii has checked this provider's ID." For a business it speaks of the person. It is
    not Meet's blue tick, and without it the page says nothing.
11. **A person decides every ID today.** No machine looks at the number, the name or the photo, no
    company gets them, and no screen says or suggests anything else. The pages for a face check say that
    this check is not available; the stand-in for one is only in builds without a server.
    - The owner wants the check to become automatic one day (2026-12-30). One rule for that day is set
      now: **a machine may say yes, never no.** What is not a clear yes goes to a person, and nobody is
      refused before a person has looked. Which company does it, what it is given and what the person
      agrees to first are a decision of its own and no part of this one. Until that decision stands,
      RB-05's rule holds: nothing is approved automatically.
12. **The end date printed on an ID is not asked for.** A date in `kyc_steps.expires_at` stops a provider
    without a person looking, and the printed date is not always the real one. The officer reads it on
    the photo and refuses an ID that has run out.

## Consequences

- Nobody has to find out by themselves that half of their ID is missing. Somebody who sent only the
  number reads "Your photo is missing" and is asked for the photo alone.
- Installed apps go on as they are, with a tile for the number and one for the photo. They offer the kinds
  of the pack, so the new lists reach them with the server. They name no country, and the account's counts.
- Somebody with a passport from another country than the one they live in can say so.
- Somebody whose approved ID is followed by one with another number cannot change it alone. The form tells
  them to write to Help & support first, and staff take the approval back (RB-05).
- Each half is decided, so an ID that is approved brings two notices. The app says "Your ID is verified" by
  the person's standing and not by the first of them.
- What a person is asked for next, from the state of the two halves and the reason of a refusal, is one
  table in three places: `idStateOf` in `suskii_domain`, `apps/web-customer/src/lib/idState.ts` and, for the
  sentence an officer reads, `askedFor` in `apps/web-admin/src/lib/idCase.ts`. Tests hold them against each
  other. Change them together.
- The order of a deploy: the database, the functions, then the staff console and the website, then the app.
  The app sends people to Help & support for something staff can do only on the new page.
- The copy of their data that somebody can ask for has, from `20261231210100` on, the kind and the country of
  the ID, and the name and the birth date where they were given. The number is not in it.
- Rwanda's old ID cards give way to a new ID with a new number in 2027. What that needs is R-39 in the risk
  register.

## What was not chosen

- **One form that makes the two old calls one after the other.** When the second is lost, half an ID is on
  file again.
- **Approve and Reject in the list.** An ID could be decided without anybody having opened its photo.
- **A length for a Rwandan number.** It would turn away good documents, and no length of the new number is
  published.
- **Asking everybody for the country that issued the ID.** For a national card it is the country of the
  account, and one more question for everybody helps few.
- **Letting the holder change an approved number.** ADR-0062 says why not, and it still holds.
- **A machine that may refuse.** A name spelt another way, a register that does not answer and a photo with
  a shadow are all cases for a person.
