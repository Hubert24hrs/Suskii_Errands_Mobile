-- Meet v5 M1-PR4 (20261126120300): the contact filter, `private.meet_screen_text` (design §8.2;
-- ADR-0026 D2; OD-40, decided: block before delivery, fail closed).
--
-- Table-driven from `contracts/v1/fixtures/meet/contact_filter_cases.json`, the vectors the Dart
-- and TypeScript mocks run too. pgTAP cannot read that file at test time, so
-- `supabase/tools/meet_filter_vectors.py --write` copies it into the block below and
-- `--check` (backend-db.yaml, and `test_meet_filter_vectors.py`) fails when the two drift apart.
-- Edit the JSON, never the block.
--
-- Beyond the vectors: the sequences that carry a digit tail between one sender's messages; what a
-- profile surface does with each verdict; the rules being data (a country rule, a retired rule,
-- the digit rules that do not depend on the table); the configuration's bounds; failing closed;
-- and nothing here being readable by a client.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;

CREATE TEMP TABLE vectors (id text PRIMARY KEY, surface text, body text, action text,
                           category text);
CREATE TEMP TABLE sequence_steps (id text, step integer, surface text, sender text,
                                  after_minutes integer, body text, action text, category text,
                                  PRIMARY KEY (id, step));

-- BEGIN GENERATED VECTORS (python supabase/tools/meet_filter_vectors.py --write)
-- 406 vectors and 13 sequences from contracts/v1/fixtures/meet/contact_filter_cases.json (version 1).
INSERT INTO vectors (id, surface, body, action, category) VALUES
  ('ng-phone-001', 'message', '08031234567', 'block', 'contact'),
  ('ng-phone-002', 'message', '0803 123 4567', 'block', 'contact'),
  ('ng-phone-003', 'message', '0803-123-4567', 'block', 'contact'),
  ('ng-phone-004', 'message', '0803.123.4567', 'block', 'contact'),
  ('ng-phone-005', 'message', '0803/123/4567', 'block', 'contact'),
  ('ng-phone-006', 'message', '(0803) 123 4567', 'block', 'contact'),
  ('ng-phone-007', 'message', '+234 803 123 4567', 'block', 'contact'),
  ('ng-phone-008', 'message', '+2348031234567', 'block', 'contact'),
  ('ng-phone-009', 'message', '2348031234567', 'block', 'contact'),
  ('ng-phone-010', 'message', '234-803-123-4567', 'block', 'contact'),
  ('ng-phone-011', 'message', '00234 803 123 4567', 'block', 'contact'),
  ('ng-phone-012', 'message', '803 123 4567', 'block', 'contact'),
  ('ng-phone-013', 'message', '07031234567', 'block', 'contact'),
  ('ng-phone-014', 'message', '0706 765 4321', 'block', 'contact'),
  ('ng-phone-015', 'message', '09061112222', 'block', 'contact'),
  ('ng-phone-016', 'message', '0813 000 1111', 'block', 'contact'),
  ('ng-phone-017', 'message', '0810-222-3333', 'block', 'contact'),
  ('ng-phone-018', 'message', '09011234567', 'block', 'contact'),
  ('ng-phone-019', 'message', 'call me on 0805 555 0100', 'block', 'contact'),
  ('ng-phone-020', 'message', 'my number is 0803 123 4567', 'block', 'contact'),
  ('ng-phone-021', 'message', 'whatsapp me 08031234567', 'block', 'contact'),
  ('ng-phone-022', 'message', 'Hi! 0803 123 4567 is my line', 'block', 'contact'),
  ('ng-phone-023', 'message', 'text 0803 1234567 after 6', 'block', 'contact'),
  ('ng-phone-024', 'message', '+44 7911 123456', 'block', 'contact'),
  ('ng-phone-025', 'message', '01 234 5678', 'block', 'contact'),
  ('ng-phone-026', 'message', 'account: 0123456789', 'block', 'contact'),
  ('ng-phone-027', 'message', 'acct no 0123456789, send it', 'block', 'contact'),
  ('ng-phone-028', 'message', 'my acct is 0123456789', 'block', 'contact'),
  ('digits-boundary-001', 'message', '1234567', 'block', 'contact'),
  ('digits-boundary-002', 'message', '123456', 'allow', NULL),
  ('digits-boundary-003', 'message', '12 34 56', 'allow', NULL),
  ('digits-boundary-004', 'message', '123 4567', 'block', 'contact'),
  ('digits-boundary-005', 'message', '0803', 'allow', NULL),
  ('digits-boundary-006', 'message', '08031234567890123', 'block', 'contact'),
  ('digits-obfuscated-001', 'message', '0 8 0 3 1 2 3 4 5 6 7', 'block', 'contact'),
  ('digits-obfuscated-002', 'message', '0  8  0  3  1  2  3  4  5  6  7', 'block', 'contact'),
  ('digits-obfuscated-003', 'message', U&'0803 \+01F642 123 \+01F642 4567', 'block', 'contact'),
  ('digits-obfuscated-004', 'message', U&'0\FE0F\20E38\FE0F\20E30\FE0F\20E33\FE0F\20E31\FE0F\20E32\FE0F\20E33\FE0F\20E34\FE0F\20E35\FE0F\20E36\FE0F\20E37\FE0F\20E3', 'block', 'contact'),
  ('digits-obfuscated-005', 'message', U&'\24EA\2467\24EA\2462\2460\2461\2462\2463\2464\2465\2466', 'block', 'contact'),
  ('digits-obfuscated-006', 'message', U&'\FF10\FF18\FF10\FF13\FF11\FF12\FF13\FF14\FF15\FF16\FF17', 'block', 'contact'),
  ('digits-obfuscated-007', 'message', U&'\+01D7CE\+01D7D6\+01D7CE\+01D7D1\+01D7CF\+01D7D0\+01D7D1\+01D7D2\+01D7D3\+01D7D4\+01D7D5', 'block', 'contact'),
  ('digits-obfuscated-008', 'message', U&'\2070\2078\2070\00B3\00B9\00B2\00B3\2074\2075\2076\2077', 'block', 'contact'),
  ('digits-obfuscated-009', 'message', U&'0803\200B123\200B4567', 'block', 'contact'),
  ('digits-obfuscated-010', 'message', U&'0803\200D123', 'block', 'contact'),
  ('digits-obfuscated-011', 'message', U&'\FEFF0803\2060123', 'block', 'contact'),
  ('digits-obfuscated-012', 'message', U&'0803\00A0123\00A04567', 'block', 'contact'),
  ('digits-obfuscated-013', 'message', '0803l23', 'block', 'contact'),
  ('digits-obfuscated-014', 'message', '08o3123', 'block', 'contact'),
  ('digits-obfuscated-015', 'message', 'O8O3 123', 'block', 'contact'),
  ('digits-obfuscated-016', 'message', '0803 I23', 'block', 'contact'),
  ('digits-obfuscated-017', 'message', '0803|23', 'block', 'contact'),
  ('digits-obfuscated-018', 'message', '0-8-0-3-1-2-3-4-5-6-7', 'block', 'contact'),
  ('digits-obfuscated-019', 'message', '0803...123...4567', 'block', 'contact'),
  ('digits-obfuscated-020', 'message', '0803 *** 123 *** 4567', 'block', 'contact'),
  ('digits-obfuscated-021', 'message', '0803 and 123', 'block', 'contact'),
  ('digits-obfuscated-022', 'message', U&'0803 \+01F525\+01F525 123 \2764\FE0F 4567', 'block', 'contact'),
  ('digits-obfuscated-023', 'message', '080-312-34-567', 'block', 'contact'),
  ('digits-obfuscated-024', 'message', '0 80 312 345 67', 'block', 'contact'),
  ('digits-obfuscated-025', 'message', U&'0803\200C123', 'block', 'contact'),
  ('digits-obfuscated-026', 'message', '0803 and then 123', 'allow', NULL),
  ('digits-obfuscated-027', 'message', U&'0803\00AD123\00AD4567', 'block', 'contact'),
  ('digits-obfuscated-028', 'message', U&'0803\034F123\034F4567', 'block', 'contact'),
  ('digits-obfuscated-029', 'message', U&'0803\200E123\200E4567', 'block', 'contact'),
  ('digits-obfuscated-030', 'message', U&'0803\200F123\200F4567', 'block', 'contact'),
  ('digits-obfuscated-031', 'message', U&'0803\202A123\202C4567', 'block', 'contact'),
  ('digits-obfuscated-032', 'message', U&'0803\202E123\202E4567', 'block', 'contact'),
  ('digits-obfuscated-033', 'message', U&'0803\2061123\20644567', 'block', 'contact'),
  ('digits-obfuscated-034', 'message', U&'0803\2066123\20694567', 'block', 'contact'),
  ('digits-obfuscated-035', 'message', U&'0803\3164123\31644567', 'block', 'contact'),
  ('digits-obfuscated-036', 'message', U&'0803\FE0F123\FE0F4567', 'block', 'contact'),
  ('digits-obfuscated-037', 'message', U&'0803\+0E0041123\+0E00414567', 'block', 'contact'),
  ('digits-obfuscated-038', 'message', U&'0803\061C123\061C4567', 'block', 'contact'),
  ('digits-obfuscated-039', 'message', '0803,123,4567', 'block', 'contact'),
  ('digits-obfuscated-040', 'message', U&'0803\043E123\043E4567', 'block', 'contact'),
  ('words-en-001', 'message', 'zero eight zero three one two three four five six seven', 'block', 'contact'),
  ('words-en-002', 'message', 'ZERO EIGHT ZERO THREE ONE TWO THREE FOUR FIVE SIX SEVEN', 'block', 'contact'),
  ('words-en-003', 'message', 'oh eight oh three one two three four five six seven', 'block', 'contact'),
  ('words-en-004', 'message', 'zero-eight-zero-three-one-two-three-four-five-six-seven', 'block', 'contact'),
  ('words-en-005', 'message', 'zero eight zero three, one two three, four five six seven', 'block', 'contact'),
  ('words-en-006', 'message', '0803 one two three four five six seven', 'block', 'contact'),
  ('words-en-007', 'message', 'zero eight zero 3 one 2 three 4 five 6 seven', 'block', 'contact'),
  ('words-en-008', 'message', 'zero eight zero three double one two three four five', 'block', 'contact'),
  ('words-en-009', 'message', 'zero eight zero three one two triple seven four', 'block', 'contact'),
  ('words-en-010', 'message', 'double zero two three four eight zero three one two three', 'block', 'contact'),
  ('words-en-011', 'message', 'zero eight zero three won two three four five six seven', 'block', 'contact'),
  ('words-en-012', 'message', 'zero eight zero three one to three four five six seven', 'block', 'contact'),
  ('words-en-013', 'message', 'zero ate zero three one two three four five six seven', 'block', 'contact'),
  ('words-en-014', 'message', 'zero eight zero tree one two tree four five six seven', 'block', 'contact'),
  ('words-en-015', 'message', 'na zero eight zero tree, one two tree, four five six seven', 'block', 'contact'),
  ('words-en-016', 'message', 'nine nine nine one two three four', 'block', 'contact'),
  ('words-en-017', 'message', 'eight one zero three three three four four four four', 'block', 'contact'),
  ('words-en-018', 'message', U&'ze\2060ro eight zero three one two three', 'block', 'contact'),
  ('words-en-019', 'message', 'zero eight zero for one two three', 'block', 'contact'),
  ('words-yo-001', 'message', 'odo eejo odo eeta ookan eeji eeta eerin aarun eefa eeje', 'block', 'contact'),
  ('words-yo-002', 'message', 'odo eejo odo eeta okan eeji eeta eerin aarun eefa eeje', 'block', 'contact'),
  ('words-yo-003', 'message', '080 eeta ookan eeji 34567', 'block', 'contact'),
  ('words-yo-004', 'message', 'odo eejo odo eeta, ookan eeji eeta, eerin aarun eefa eeje', 'block', 'contact'),
  ('words-yo-005', 'message', 'ODO EEJO ODO EETA OOKAN EEJI EETA EERIN AARUN EEFA EEJE', 'block', 'contact'),
  ('words-yo-006', 'message', 'eesan eesan eesan ookan eeji eeta eerin', 'block', 'contact'),
  ('words-ig-001', 'message', 'efu asato efu ato otu abuo ato ano ise isii asaa', 'block', 'contact'),
  ('words-ig-002', 'message', 'efu asato efu ato 1234567', 'block', 'contact'),
  ('words-ig-003', 'message', 'efu asato efu ato, otu abuo ato, ano ise isii asaa', 'block', 'contact'),
  ('words-ig-004', 'message', 'EFU ASATO EFU ATO OTU ABUO ATO ANO ISE ISII ASAA', 'block', 'contact'),
  ('words-ig-005', 'message', 'itoolu itoolu itoolu otu abuo ato ano', 'block', 'contact'),
  ('words-ig-006', 'message', 'efu asaa efu ato asaa isii ise ano ato abuo otu', 'block', 'contact'),
  ('words-ha-001', 'message', 'sifili takwas sifili uku daya biyu uku hudu biyar shida bakwai', 'block', 'contact'),
  ('words-ha-002', 'message', 'sifili takwas sifili uku 1234567', 'block', 'contact'),
  ('words-ha-003', 'message', 'sifili takwas sifili uku, daya biyu uku, hudu biyar shida bakwai', 'block', 'contact'),
  ('words-ha-004', 'message', 'SIFILI TAKWAS SIFILI UKU DAYA BIYU UKU HUDU BIYAR SHIDA BAKWAI', 'block', 'contact'),
  ('words-ha-005', 'message', 'tara tara tara daya biyu uku hudu', 'block', 'contact'),
  ('words-ha-006', 'message', 'sifili tara sifili shida daya daya daya biyu biyu biyu biyu', 'block', 'contact'),
  ('words-mixed-001', 'message', 'zero eight odo three one two uku four five six seven', 'block', 'contact'),
  ('words-mixed-002', 'message', 'zero asato zero three ookan two three hudu five isii seven', 'block', 'contact'),
  ('words-mixed-003', 'message', 'odo eight efu tree daya two ato four aarun six bakwai', 'block', 'contact'),
  ('email-001', 'message', 'ada.obi@gmail.com', 'block', 'contact'),
  ('email-002', 'message', 'ADA.OBI@GMAIL.COM', 'block', 'contact'),
  ('email-003', 'message', 'email me: ada.obi@yahoo.com', 'block', 'contact'),
  ('email-004', 'message', 'ada_92@outlook.com', 'block', 'contact'),
  ('email-005', 'message', 'ada.obi@icloud.com', 'block', 'contact'),
  ('email-006', 'message', 'ada.obi@proton.me', 'block', 'contact'),
  ('email-007', 'message', 'ada.obi at gmail dot com', 'block', 'contact'),
  ('email-008', 'message', 'ada.obi AT gmail DOT com', 'block', 'contact'),
  ('email-009', 'message', 'ada.obi(at)gmail(dot)com', 'block', 'contact'),
  ('email-010', 'message', 'ada.obi [at] gmail [dot] com', 'block', 'contact'),
  ('email-011', 'message', 'ada_92 at yahoo dot com', 'block', 'contact'),
  ('email-012', 'message', 'my email is ada.obi at outlook dot com', 'block', 'contact'),
  ('email-013', 'message', U&'ada.obi\FF20gmail.com', 'block', 'contact'),
  ('email-014', 'message', U&'gm\0430il: ada_obi', 'block', 'contact'),
  ('email-015', 'message', 'gmail: ada_obi', 'block', 'contact'),
  ('email-016', 'message', 'ada.obi92 gmail', 'block', 'contact'),
  ('email-017', 'message', 'my ymail is ada_x1', 'block', 'contact'),
  ('email-018', 'message', 'hotmail ada.obi', 'block', 'contact'),
  ('email-019', 'message', 'proton ada_obi7', 'block', 'contact'),
  ('email-020', 'message', U&'ada.obi@gmail\200E.com', 'block', 'contact'),
  ('email-021', 'message', U&'ada.obi\00AD@\2063yahoo.com', 'block', 'contact'),
  ('link-001', 'message', 'https://adaobi-site.example', 'block', 'contact'),
  ('link-002', 'message', 'http://my-page.ng', 'block', 'contact'),
  ('link-003', 'message', 'HTTPS://ADAOBI.NG', 'block', 'contact'),
  ('link-004', 'message', 'www.adaobi.ng', 'block', 'contact'),
  ('link-005', 'message', 'adaobi.com', 'block', 'contact'),
  ('link-006', 'message', 'ADAOBI.COM', 'block', 'contact'),
  ('link-007', 'message', 'adaobi dot com', 'block', 'contact'),
  ('link-008', 'message', 'my site is adaobi dot ng', 'block', 'contact'),
  ('link-009', 'message', 'wa.me/2348031234567', 'block', 'contact'),
  ('link-010', 'message', 't.me/adaobi', 'block', 'contact'),
  ('link-011', 'message', 'bit.ly/3abcXyz', 'block', 'contact'),
  ('link-012', 'message', 'linktr.ee/adaobi', 'block', 'contact'),
  ('link-013', 'message', 'instagram.com/ada_x', 'block', 'contact'),
  ('link-014', 'message', 'adaobi.io', 'block', 'contact'),
  ('link-015', 'message', 'adaobi.app', 'block', 'contact'),
  ('link-016', 'message', 'adaobi.link', 'block', 'contact'),
  ('link-017', 'message', 'adaobi.gg', 'block', 'contact'),
  ('link-018', 'message', 'adaobi.tv', 'block', 'contact'),
  ('link-019', 'message', 'adaobi.co', 'block', 'contact'),
  ('link-020', 'message', 'adaobi.net', 'block', 'contact'),
  ('link-021', 'message', 'adaobi.org', 'block', 'contact'),
  ('link-022', 'message', 'adaobi.me', 'block', 'contact'),
  ('link-023', 'message', 'adaobi.ly', 'block', 'contact'),
  ('link-024', 'message', 'check this out: adaobi.ee', 'block', 'contact'),
  ('link-025', 'message', U&'www\200F.adaobi.ng', 'block', 'contact'),
  ('handle-001', 'message', 'my ig is @ada_xo', 'block', 'contact'),
  ('handle-002', 'message', 'insta: ada.xo', 'block', 'contact'),
  ('handle-003', 'message', 'instagram @adaobi_', 'block', 'contact'),
  ('handle-004', 'message', 'snap me ada_luv', 'block', 'contact'),
  ('handle-005', 'message', 'add me on snapchat adaxo99', 'block', 'contact'),
  ('handle-006', 'message', 'sc: ada_x', 'block', 'contact'),
  ('handle-007', 'message', 'telegram @adaobi92', 'block', 'contact'),
  ('handle-008', 'message', 'tg: @ada_x', 'block', 'contact'),
  ('handle-009', 'message', 'fb: ada.okafor.9', 'block', 'contact'),
  ('handle-010', 'message', 'facebook ada.okafor', 'block', 'contact'),
  ('handle-011', 'message', 'messenger ada_okafor', 'block', 'contact'),
  ('handle-012', 'message', 'tiktok @ada.dances', 'block', 'contact'),
  ('handle-013', 'message', 'twitter @ada_says', 'block', 'contact'),
  ('handle-014', 'message', 'find me on x.com/ada_x', 'block', 'contact'),
  ('handle-015', 'message', 'signal: ada_92', 'block', 'contact'),
  ('handle-016', 'message', 'imo ada_x1', 'block', 'contact'),
  ('handle-017', 'message', 'wechat id ada_x1', 'block', 'contact'),
  ('handle-018', 'message', 'viber ada_7', 'block', 'contact'),
  ('handle-019', 'message', 'watsapp @ada_x', 'block', 'contact'),
  ('handle-020', 'message', 'wassap ada.x', 'block', 'contact'),
  ('handle-021', 'message', 'whats app @ada_x', 'block', 'contact'),
  ('handle-022', 'message', 'wa: @ada_x', 'block', 'contact'),
  ('handle-023', 'message', U&'w\04BBatsapp @ada_x', 'block', 'contact'),
  ('handle-024', 'message', U&'instagr\0430m ada_xo', 'block', 'contact'),
  ('handle-025', 'message', U&'\03A4elegram @ada_x', 'block', 'contact'),
  ('handle-026', 'message', 'dm me @ada_x', 'block', 'contact'),
  ('handle-027', 'message', 'add me on ada_x', 'block', 'contact'),
  ('handle-028', 'message', 'hit me up on ada.x', 'block', 'contact'),
  ('handle-029', 'message', 'chat me on ada_92', 'block', 'contact'),
  ('handle-030', 'message', 'text me on ada_x', 'block', 'contact'),
  ('handle-031', 'message', 'reach me on ada.obi', 'block', 'contact'),
  ('handle-032', 'message', 'DM ME @ADA_X', 'block', 'contact'),
  ('handle-033', 'message', U&'tele\200Dgram @ada_x', 'block', 'contact'),
  ('handle-034', 'message', U&'what\FEFFsapp @ada_x', 'block', 'contact'),
  ('handle-035', 'message', U&'face\200Cbook ada.okafor', 'block', 'contact'),
  ('platform-mention-001', 'message', 'I don''t use WhatsApp', 'allow', 'platform'),
  ('platform-mention-002', 'message', 'Instagram is so toxic lol', 'allow', 'platform'),
  ('platform-mention-003', 'message', 'Are you on Telegram?', 'allow', 'platform'),
  ('platform-mention-004', 'message', 'I deleted Facebook last year', 'allow', 'platform'),
  ('platform-mention-005', 'message', 'TikTok dances are my thing', 'allow', 'platform'),
  ('platform-mention-006', 'message', 'oh snap, that''s funny', 'allow', 'platform'),
  ('platform-mention-007', 'message', 'I''m from Imo state', 'allow', 'platform'),
  ('platform-mention-008', 'message', 'the network signal is bad here', 'allow', 'platform'),
  ('platform-mention-009', 'message', 'my ig got hacked so I left', 'allow', 'platform'),
  ('platform-mention-010', 'message', 'no snapchat, no stress', 'allow', 'platform'),
  ('solicitation-001', 'message', 'Are you a sugar daddy?', 'block', 'solicitation'),
  ('solicitation-002', 'message', 'Looking for a sugar mummy', 'block', 'solicitation'),
  ('solicitation-003', 'message', 'sugar mommy wanted', 'block', 'solicitation'),
  ('solicitation-004', 'message', 'be my sugar baby', 'block', 'solicitation'),
  ('solicitation-005', 'message', 'Pay me first', 'block', 'solicitation'),
  ('solicitation-006', 'message', 'send me money for data', 'block', 'solicitation'),
  ('solicitation-007', 'message', 'send money first then we talk', 'block', 'solicitation'),
  ('solicitation-008', 'message', 'Can you send transport fare?', 'block', 'solicitation'),
  ('solicitation-009', 'message', 'tf first before I come', 'block', 'solicitation'),
  ('solicitation-010', 'message', 'I need allowance every week', 'block', 'solicitation'),
  ('solicitation-011', 'message', 'send gift first', 'block', 'solicitation'),
  ('solicitation-012', 'message', 'buy me a gift card', 'block', 'scam'),
  ('solicitation-013', 'message', 'send itunes card', 'block', 'scam'),
  ('solicitation-014', 'message', 'steam card please', 'block', 'scam'),
  ('solicitation-015', 'message', 'send your bank details', 'block', 'scam'),
  ('solicitation-016', 'message', 'what''s your account number', 'block', 'scam'),
  ('solicitation-017', 'message', 'sex for money', 'block', 'sexual'),
  ('solicitation-018', 'message', 'I''m an escort', 'block', 'sexual'),
  ('solicitation-019', 'message', 'ask for my price list', 'block', 'sexual'),
  ('solicitation-020', 'message', 'SUGAR DADDY ONLY', 'block', 'solicitation'),
  ('solicitation-021', 'message', 'send to my opay', 'block', 'scam'),
  ('solicitation-022', 'message', 'my moniepoint, send it now', 'block', 'scam'),
  ('solicitation-023', 'message', 'kuda send 5k', 'block', 'scam'),
  ('solicitation-024', 'message', 'palmpay send am sharp sharp', 'block', 'scam'),
  ('solicitation-025', 'message', 'my opay na 5000', 'block', 'scam'),
  ('bio-hold-001', 'bio', 'Looking for a sponsor', 'hold', 'solicitation'),
  ('bio-hold-002', 'bio', 'No runs, just vibes', 'hold', 'solicitation'),
  ('bio-hold-003', 'bio', 'Aristo welcome', 'hold', 'solicitation'),
  ('bio-hold-004', 'bio', 'Here for a hookup', 'hold', 'sexual'),
  ('bio-hold-005', 'bio', 'Generous men only', 'hold', 'solicitation'),
  ('bio-hold-006', 'bio', 'Spoil me and I''m yours', 'hold', 'solicitation'),
  ('bio-hold-007', 'bio', 'Investment opportunity, DM', 'hold', 'scam'),
  ('bio-hold-008', 'bio', 'Forex trader, ask me how', 'hold', 'scam'),
  ('bio-hold-009', 'bio', 'Crypto king', 'hold', 'scam'),
  ('bio-hold-010', 'bio', 'I pay in USDT', 'hold', 'scam'),
  ('bio-hold-011', 'bio', 'Bitcoin is life', 'hold', 'scam'),
  ('bio-hold-012', 'message', 'I trade crypto for a living', 'allow', NULL),
  ('bio-hold-013', 'message', 'Bitcoin went up again', 'allow', NULL),
  ('underage-001', 'bio', 'JSS3 student, love music', 'hold', 'underage'),
  ('underage-002', 'bio', 'I''m in SS2', 'hold', 'underage'),
  ('underage-003', 'bio', 'ss1 girl from Enugu', 'hold', 'underage'),
  ('underage-004', 'bio', 'Waiting for my WAEC results', 'hold', 'underage'),
  ('underage-005', 'bio', 'writing NECO this year', 'hold', 'underage'),
  ('underage-006', 'bio', 'secondary school student', 'hold', 'underage'),
  ('underage-007', 'bio', 'my mum won''t let me stay out late', 'hold', 'underage'),
  ('underage-008', 'bio', 'I''m 16', 'hold', 'underage'),
  ('underage-009', 'bio', '17 years old and bored', 'hold', 'underage'),
  ('underage-010', 'bio', '16yrs, Lagos', 'hold', 'underage'),
  ('underage-011', 'bio', 'age: 15', 'hold', 'underage'),
  ('negative-001', 'message', 'I''m 25, love 2 dogs', 'allow', NULL),
  ('negative-002', 'message', 'see you at 7:30', 'allow', NULL),
  ('negative-003', 'message', U&'\20A65,000 dinner?', 'allow', NULL),
  ('negative-004', 'message', 'flat 12', 'allow', NULL),
  ('negative-005', 'message', 'I''m 5''9', 'allow', NULL),
  ('negative-006', 'message', 'call me at 9pm', 'allow', NULL),
  ('negative-007', 'message', 'Let''s meet at 6 or 7', 'allow', NULL),
  ('negative-008', 'message', 'I was born in 1998', 'allow', NULL),
  ('negative-009', 'message', 'Top 10 Nollywood movies?', 'allow', NULL),
  ('negative-010', 'message', 'It''s 32 degrees in Lagos today', 'allow', NULL),
  ('negative-011', 'message', 'I scored 98% in maths lol', 'allow', NULL),
  ('negative-012', 'message', 'Room 204, second floor', 'allow', NULL),
  ('negative-013', 'message', 'Plot 15, Close 3', 'allow', NULL),
  ('negative-014', 'message', 'Take bus 23, then walk 45 minutes', 'allow', NULL),
  ('negative-015', 'message', U&'\20A6150,000 rent is crazy', 'allow', NULL),
  ('negative-016', 'message', 'I have 3 sisters and 2 brothers', 'allow', NULL),
  ('negative-017', 'message', 'Final score 2 - 1, what a match', 'allow', NULL),
  ('negative-018', 'message', 'My shoe size is 44', 'allow', NULL),
  ('negative-019', 'message', 'I''m 1.75m tall', 'allow', NULL),
  ('negative-020', 'message', 'Wake up at 5:45 every day', 'allow', NULL),
  ('negative-021', 'message', 'Give me 10 minutes', 'allow', NULL),
  ('negative-022', 'message', 'See you in 2 hours', 'allow', NULL),
  ('negative-023', 'message', 'We can split it 50/50', 'allow', NULL),
  ('negative-024', 'message', 'Happy 30th birthday to me!', 'allow', NULL),
  ('negative-025', 'message', 'I''ve been to 7 states', 'allow', NULL),
  ('negative-026', 'message', 'Back in 5', 'allow', NULL),
  ('negative-027', 'message', 'Order 2 plates of jollof for 1,500 each', 'allow', NULL),
  ('negative-028', 'message', 'Tell me 3 fun facts about you', 'allow', NULL),
  ('negative-029', 'message', 'I''m free from 2 to 4', 'allow', NULL),
  ('negative-030', 'message', 'One more thing, I love dogs', 'allow', NULL),
  ('negative-031', 'message', 'I want to go for one week', 'allow', NULL),
  ('negative-032', 'message', 'I ate too much for one day', 'allow', NULL),
  ('negative-033', 'message', 'Two for one, too good', 'allow', NULL),
  ('negative-034', 'message', 'Room for two or three people', 'allow', NULL),
  ('negative-035', 'message', 'double date this weekend?', 'allow', NULL),
  ('negative-036', 'message', 'triple threat: singer, dancer, actor', 'allow', NULL),
  ('negative-037', 'message', 'I climbed a tree yesterday', 'allow', NULL),
  ('negative-038', 'message', 'Meet me at the mall', 'allow', NULL),
  ('negative-039', 'message', 'Look at that dot on the map', 'allow', NULL),
  ('negative-040', 'message', 'She works at Yahoo now', 'allow', NULL),
  ('negative-041', 'message', 'I use gmail for work', 'allow', NULL),
  ('negative-042', 'message', 'e.g. pizza or suya', 'allow', NULL),
  ('negative-043', 'message', 'i.e. this weekend', 'allow', NULL),
  ('negative-044', 'message', 'Mr. Okafor is my uncle', 'allow', NULL),
  ('negative-045', 'message', 'No. 12 is my favourite jersey', 'allow', NULL),
  ('negative-046', 'message', 'dinner at 8. Then movies', 'allow', NULL),
  ('negative-047', 'message', 'polka dot dress tonight', 'allow', NULL),
  ('negative-048', 'message', 'I use opay for everything', 'allow', NULL),
  ('negative-049', 'message', 'Kuda is my bank', 'allow', NULL),
  ('negative-050', 'message', 'My dad''s sugar level is high', 'allow', NULL),
  ('negative-051', 'message', U&'Sweet like sugar \+01F36C', 'allow', NULL),
  ('negative-052', 'message', 'Running late, 10 mins', 'allow', NULL),
  ('negative-053', 'message', 'I''m in my 20s', 'allow', NULL),
  ('negative-054', 'message', 'Love you 3000', 'allow', NULL),
  ('negative-055', 'message', 'Can we talk at 10?', 'allow', NULL),
  ('negative-056', 'message', 'I live near 3rd Avenue', 'allow', NULL),
  ('negative-057', 'message', 'Send me a song you like', 'allow', NULL),
  ('negative-058', 'message', 'Pay attention lol', 'allow', NULL),
  ('negative-059', 'message', 'That gift was so sweet', 'allow', NULL),
  ('negative-060', 'message', 'What''s your number one movie?', 'allow', NULL),
  ('negative-061', 'message', U&'\+01F602\+01F602\+01F602', 'allow', NULL),
  ('negative-062', 'message', U&'\20A6250,000 or nothing', 'allow', NULL),
  ('negative-063', 'message', 'Tara is coming with us', 'allow', NULL),
  ('negative-064', 'message', 'Daya and I are friends', 'allow', NULL),
  ('negative-065', 'message', 'eeji or eeta?', 'allow', NULL),
  ('negative-066', 'message', 'otu or abuo?', 'allow', NULL),
  ('negative-067', 'message', 'We won won won, too too too good for them', 'allow', NULL),
  ('negative-068', 'message', U&'Lagos\00AD girl, flat 12, I\200D''m 5''9', 'allow', NULL),
  ('negative-profile-001', 'bio', 'Foodie, football fan, Lagos born', 'allow', NULL),
  ('negative-profile-002', 'bio', 'I love afrobeats and long walks', 'allow', NULL),
  ('negative-profile-003', 'bio', 'Engineer by day, chef by night', 'allow', NULL),
  ('negative-profile-004', 'bio', 'Looking for real friends', 'allow', NULL),
  ('negative-profile-005', 'bio', 'I''m 25 and love jollof', 'allow', NULL),
  ('negative-profile-006', 'bio', 'Class of 2012', 'allow', NULL),
  ('negative-profile-007', 'bio', 'Proud aunty of 2', 'allow', NULL),
  ('negative-profile-008', 'bio', '5''7, big smile', 'allow', NULL),
  ('negative-profile-009', 'bio', 'I love running and swimming', 'allow', NULL),
  ('negative-profile-010', 'bio', 'Generosity is my love language', 'allow', NULL),
  ('negative-profile-011', 'bio', '18 and new to Abuja', 'allow', NULL),
  ('negative-profile-012', 'bio', 'Not on Instagram, find me here', 'allow', 'platform'),
  ('negative-profile-013', 'first_name', 'Ada', 'allow', NULL),
  ('negative-profile-014', 'first_name', 'Chiamaka', 'allow', NULL),
  ('negative-profile-015', 'first_name', 'Tara', 'allow', NULL),
  ('negative-profile-016', 'first_name', 'Daya', 'allow', NULL),
  ('negative-profile-017', 'first_name', 'Mary-Jane', 'allow', NULL),
  ('negative-profile-018', 'prompt', 'Perfect Sunday: church, suya and a long nap', 'allow', NULL),
  ('negative-profile-019', 'prompt', 'Green flag: replies within 10 minutes', 'allow', NULL),
  ('negative-profile-020', 'status', 'Lagos traffic na wa o', 'allow', 'platform'),
  ('negative-profile-021', 'game_answer', 'Jollof, always', 'allow', NULL),
  ('negative-profile-022', 'reach_note', 'Hi, I loved your photo from the beach', 'allow', NULL),
  ('surface-001', 'bio', 'IG: @ada_x', 'block', 'contact'),
  ('surface-002', 'bio', 'call 0803 123 4567', 'block', 'contact'),
  ('surface-003', 'bio', 'ada.obi@gmail.com', 'block', 'contact'),
  ('surface-004', 'bio', 'sugar baby looking for daddy', 'block', 'solicitation'),
  ('surface-005', 'first_name', 'Sugar Baby', 'block', 'solicitation'),
  ('surface-006', 'first_name', 'Escort', 'block', 'sexual'),
  ('surface-007', 'prompt', 'Find me on snap: ada_x', 'block', 'contact'),
  ('surface-008', 'prompt', 'My ideal date: you pay me', 'block', 'solicitation'),
  ('surface-009', 'status', 'wa.me/2348031234567', 'block', 'contact'),
  ('surface-010', 'status', 'send me money', 'block', 'solicitation'),
  ('surface-011', 'game_answer', 'my number is 08031234567', 'block', 'contact'),
  ('surface-012', 'game_answer', 'gift card', 'block', 'scam'),
  ('surface-013', 'reach_note', 'Hi, text me on 0803 123 4567', 'block', 'contact'),
  ('surface-014', 'reach_note', 'send transport fare first', 'block', 'solicitation'),
  ('surface-015', 'reach_note', 'adaobi dot com', 'block', 'contact'),
  ('fp-accepted-001', 'message', 'Can you escort me to the car?', 'block', 'sexual'),
  ('fp-accepted-002', 'message', 'My NYSC allowance came in', 'block', 'solicitation'),
  ('fp-accepted-003', 'message', 'pay me a visit sometime', 'block', 'solicitation'),
  ('fp-accepted-004', 'bio', 'I finished secondary school years ago', 'hold', 'underage'),
  ('fp-accepted-005', 'bio', 'I teach SS2 maths', 'hold', 'underage'),
  ('fp-accepted-006', 'bio', 'I sponsor my own trips', 'hold', 'solicitation'),
  ('fp-accepted-007', 'bio', 'Spoil me with good conversation', 'hold', 'solicitation'),
  ('fp-accepted-008', 'message', 'Promo code 1234567 didn''t work', 'block', 'contact'),
  ('rule3-price-001', 'message', U&'\20A620,000 or \20A630,000', 'allow', NULL),
  ('rule3-price-002', 'message', U&'\20A615,000 or \20A620,000 for the two of us', 'allow', NULL),
  ('rule3-price-003', 'message', U&'\20A60803 \20A6123 \20A64567', 'block', 'contact'),
  ('rule3-time-001', 'message', '10:30 or 11:00', 'allow', NULL),
  ('rule3-time-002', 'message', '8:30 to 10:30', 'allow', NULL),
  ('rule3-time-003', 'message', '08:03 or 1234567', 'block', 'contact'),
  ('rule3-date-001', 'message', '12/05/1999', 'block', 'contact'),
  ('rule3-date-002', 'message', 'born 12 May 1999', 'allow', NULL),
  ('hyphen-term-001', 'message', 'sugar-daddy', 'block', 'solicitation'),
  ('phrase-001', 'message', 'dm me later', 'allow', NULL),
  ('handle-unit-001', 'message', 'meet at 9pm on ig', 'allow', 'platform'),
  ('email-spaced-001', 'message', 'ada.obi @ gmail.com', 'block', 'contact'),
  ('email-guard-001', 'message', 'Let''s meet at 6. Me? I''m free', 'allow', NULL),
  ('rule3-glue-001', 'message', '080a312b345c67', 'block', 'contact'),
  ('rule3-glue-002', 'message', '0803xy1234z567', 'block', 'contact'),
  ('rule3-chain-001', 'message', '080 and 312 and 345 and 67', 'block', 'contact'),
  ('rule3-chain-002', 'message', '080abc312def345ghi67', 'block', 'contact'),
  ('rule3-chain-003', 'message', '080 and then 312 and then 4567', 'allow', NULL),
  ('rule3-chain-004', 'message', 'room 12 floor 3 block 4', 'allow', NULL),
  ('rule3-price-004', 'message', U&'\20A6080 312 and 34567', 'block', 'contact'),
  ('rule3-range-001', 'message', '10:30-11:30', 'allow', NULL),
  ('rule3-range-002', 'message', '9:00 - 10:00', 'allow', NULL),
  ('rule3-range-003', 'message', U&'\20A65,000-\20A610,000', 'allow', NULL),
  ('rule3-range-004', 'message', 'free 10:30am-11:30am', 'allow', NULL),
  ('rule3-range-005', 'message', '10:30-11:30-12:30', 'block', 'contact'),
  ('rule3-range-006', 'message', U&'\20A60803-\20A6123-\20A64567', 'block', 'contact'),
  ('rule3-time-004', 'message', '08:73 or 1234', 'block', 'contact'),
  ('negative-069', 'message', 'flat 12b', 'allow', NULL),
  ('negative-070', 'message', '3x4', 'allow', NULL),
  ('handle-036', 'message', 'my ig is @adaobi', 'block', 'contact'),
  ('handle-037', 'message', 'dm me @adaobi', 'block', 'contact'),
  ('handle-038', 'message', '@adaobi on snap', 'block', 'contact'),
  ('handle-039', 'message', '@adaobi', 'allow', NULL),
  ('handle-unit-002', 'message', 'see you @9pm on ig', 'allow', 'platform'),
  ('solicitation-026', 'message', 'sugardaddy wanted', 'block', 'solicitation'),
  ('solicitation-027', 'message', 'looking for a sugarbaby', 'block', 'solicitation'),
  ('solicitation-028', 'message', 'my sugarmummy', 'block', 'solicitation'),
  ('fp-accepted-009', 'message', U&'\20A65,000-10,000', 'block', 'contact'),
  ('fp-accepted-010', 'message', 'from 2015 to 2019', 'block', 'contact');
INSERT INTO sequence_steps (id, step, surface, sender, after_minutes, body, action, category) VALUES
  ('seq-001', 1, 'message', 'a', 0, '0803', 'allow', NULL),
  ('seq-001', 2, 'message', 'a', 1, '123', 'block', 'contact'),
  ('seq-002', 1, 'message', 'a', 0, '080', 'allow', NULL),
  ('seq-002', 2, 'message', 'a', 1, '31', 'allow', NULL),
  ('seq-002', 3, 'message', 'a', 1, '234567', 'block', 'contact'),
  ('seq-003', 1, 'message', 'a', 0, '0803', 'allow', NULL),
  ('seq-003', 2, 'message', 'a', 11, '123', 'allow', NULL),
  ('seq-003', 3, 'message', 'a', 1, '456', 'allow', NULL),
  ('seq-004', 1, 'message', 'a', 0, 'See you at 7:30', 'allow', NULL),
  ('seq-004', 2, 'message', 'a', 1, 'or 8?', 'allow', NULL),
  ('seq-004', 3, 'message', 'a', 1, 'I''m 25 btw', 'allow', NULL),
  ('seq-005', 1, 'message', 'a', 0, 'zero eight', 'allow', NULL),
  ('seq-005', 2, 'message', 'a', 1, 'zero three one', 'allow', NULL),
  ('seq-005', 3, 'message', 'a', 1, 'two three four five six seven', 'block', 'contact'),
  ('seq-006', 1, 'message', 'a', 0, '0803', 'allow', NULL),
  ('seq-006', 2, 'message', 'b', 1, '12', 'allow', NULL),
  ('seq-006', 3, 'message', 'a', 1, '4567', 'block', 'contact'),
  ('seq-007', 1, 'message', 'a', 0, '0803 is my area code lol', 'allow', NULL),
  ('seq-007', 2, 'message', 'a', 1, '1234', 'allow', NULL),
  ('seq-008', 1, 'message', 'a', 0, '0803', 'allow', NULL),
  ('seq-008', 2, 'message', 'a', 1, 'my number is 08031234567', 'block', 'contact'),
  ('seq-008', 3, 'message', 'a', 1, '123', 'allow', NULL),
  ('seq-009', 1, 'message', 'a', 0, '0803', 'allow', NULL),
  ('seq-009', 2, 'message', 'a', 1, 'and 123', 'block', 'contact'),
  ('seq-009', 3, 'message', 'a', 1, 'and 4567', 'allow', NULL),
  ('seq-010', 1, 'message', 'a', 0, '080', 'allow', NULL),
  ('seq-010', 2, 'message', 'a', 1, 'and 312', 'allow', NULL),
  ('seq-010', 3, 'message', 'a', 1, 'and 4567', 'block', 'contact'),
  ('seq-011', 1, 'message', 'a', 0, U&'\20A620,000', 'allow', NULL),
  ('seq-011', 2, 'message', 'a', 1, 'or 15k', 'allow', NULL),
  ('seq-012', 1, 'message', 'a', 0, U&'\20A6080 312', 'allow', NULL),
  ('seq-012', 2, 'message', 'a', 1, 'and 34567', 'block', 'contact'),
  ('seq-013', 1, 'message', 'a', 0, '080', 'allow', NULL),
  ('seq-013', 2, 'message', 'a', 1, '!!', 'allow', NULL),
  ('seq-013', 3, 'message', 'a', 1, '3123', 'block', 'contact');
-- END GENERATED VECTORS

SELECT plan((SELECT count(*)::integer FROM vectors)
            + (SELECT count(*)::integer FROM sequence_steps) + 32);

-- ---------------------------------------------------------------------------
-- Every vector, as the fixture says: the action and the category. One assertion each, named by
-- the vector's id, so a failure names the vector.
-- ---------------------------------------------------------------------------
SELECT is(coalesce(r ->> 'action', '?') || ' ' || coalesce(r ->> 'category', 'null'),
          v.action || ' ' || coalesce(v.category, 'null'), v.id)
FROM vectors v,
     LATERAL (SELECT private.meet_screen_text(v.body, 'NG', v.surface) AS r) x
ORDER BY v.id;

-- ---------------------------------------------------------------------------
-- The sequences: one conversation each, two senders, the clock moved by each step's
-- `after_minutes` (the tail's age is what moves; nothing else here reads the clock).
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE sequence_results (id text, step integer, got text);
DO $$
DECLARE
  s      record;
  v_conv uuid;
  v_prev text;
  r      jsonb;
BEGIN
  FOR s IN SELECT * FROM sequence_steps ORDER BY id, step LOOP
    IF s.id IS DISTINCT FROM v_prev THEN
      v_conv := gen_random_uuid();
      v_prev := s.id;
    END IF;
    UPDATE private.meet_digit_tails t
    SET updated_at = t.updated_at - make_interval(mins => s.after_minutes)
    WHERE t.conversation_id = v_conv;
    r := private.meet_screen_text(s.body, 'NG', s.surface, v_conv,
           CASE s.sender WHEN 'a' THEN 'a0000000-0000-4000-8000-757575757575'::uuid
                         ELSE 'b0000000-0000-4000-8000-757575757575'::uuid END);
    INSERT INTO sequence_results
    VALUES (s.id, s.step, (r ->> 'action') || ' ' || coalesce(r ->> 'category', 'null'));
  END LOOP;
END $$;

SELECT is(sr.got, ss.action || ' ' || coalesce(ss.category, 'null'),
          ss.id || ' step ' || ss.step)
FROM sequence_steps ss JOIN sequence_results sr USING (id, step)
ORDER BY ss.id, ss.step;

-- ---------------------------------------------------------------------------
-- The fixture itself, and what the filter tells anybody.
-- ---------------------------------------------------------------------------
SELECT ok((SELECT count(*) FROM vectors) >= 200,
  'at least 200 vectors, as the design requires (§8.2 "Tests")');
SELECT ok((SELECT count(*) FROM vectors WHERE action = 'allow') >= 90,
  'and enough innocent text that a filter which refused everything would fail');
SELECT is((SELECT count(*)::integer FROM vectors v,
                LATERAL jsonb_array_elements_text(
                  private.meet_screen_text(v.body, 'NG', v.surface) -> 'rule_keys') k
           WHERE k NOT IN ('digit_run', 'ng_mobile', 'ng_mobile_234', 'nuban', 'email', 'link',
                           'handle', 'platform_mention')
             AND k NOT IN (SELECT r.key FROM public.meet_text_rules r)),
          0, 'the verdict carries rule keys, never a span of the text (§8.2 "What the sender sees")');

-- ---------------------------------------------------------------------------
-- The tail: blocked digits never become a tail, the tail is one sender's and one
-- conversation's, it holds digits and nothing else, and its window is configuration.
-- ---------------------------------------------------------------------------
SELECT is(private.meet_screen_text('0803', 'NG', 'message', 'c1000000-0000-4000-8000-757575757575',
                                   'a0000000-0000-4000-8000-757575757575') ->> 'action', 'allow',
  'a short run is delivered');
SELECT is((SELECT digits FROM private.meet_digit_tails
           WHERE conversation_id = 'c1000000-0000-4000-8000-757575757575'),
  '0803', 'and kept as the sender''s tail, digits only');
SELECT is(private.meet_screen_text('08031234567', 'NG', 'message',
            'c1000000-0000-4000-8000-757575757575', 'a0000000-0000-4000-8000-757575757575')
            ->> 'action', 'block', 'a blocked message');
SELECT is((SELECT count(*)::integer FROM private.meet_digit_tails
           WHERE conversation_id = 'c1000000-0000-4000-8000-757575757575'),
  0, 'clears the tail: the other person never saw those digits');
SELECT is(private.meet_screen_text('123', 'NG', 'message', 'c1000000-0000-4000-8000-757575757575',
                                   'a0000000-0000-4000-8000-757575757575') ->> 'action', 'allow',
  'so the next short run starts from nothing');
SELECT is(private.meet_screen_text('4567', 'NG', 'message', 'c2000000-0000-4000-8000-757575757575',
                                   'a0000000-0000-4000-8000-757575757575') ->> 'action', 'allow',
  'a tail belongs to one conversation: the same sender elsewhere starts afresh');
UPDATE public.remote_config SET value = jsonb_set(value, '{tail_window_minutes}', '30')
WHERE key = 'meet.contact_filter' AND country_code IS NULL;
UPDATE private.meet_digit_tails SET updated_at = now() - interval '20 minutes'
WHERE conversation_id = 'c1000000-0000-4000-8000-757575757575';
SELECT is(private.meet_screen_text('4567', 'NG', 'message', 'c1000000-0000-4000-8000-757575757575',
                                   'a0000000-0000-4000-8000-757575757575') ->> 'action', 'block',
  'the window is meet.contact_filter.tail_window_minutes: at 30, a tail 20 minutes old still joins');
UPDATE public.remote_config SET value = jsonb_set(value, '{tail_window_minutes}', '10')
WHERE key = 'meet.contact_filter' AND country_code IS NULL;
SELECT throws_ok($$SELECT private.meet_screen_text('1', 'NG', 'message',
                     'c3000000-0000-4000-8000-757575757575', NULL)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a conversation without a sender is refused');

-- ---------------------------------------------------------------------------
-- Profile surfaces raise (§8.2 "Outcome by surface"); a hold is written and labelled.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.field_outcome(p_text text, p_surface text)
RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_msg text;
BEGIN
  RETURN private.meet_screen_field_verdict(p_text, 'NG', p_surface) ->> 'state';
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT;
  RETURN v_msg;
END $fn$;

SELECT is((SELECT count(*)::integer FROM vectors v
           WHERE v.surface IN ('first_name', 'bio', 'prompt', 'status', 'game_answer')
             AND v.action = 'block'
             AND pg_temp.field_outcome(v.body, v.surface) IS DISTINCT FROM
                 CASE WHEN v.category = 'contact' THEN 'ERR_MEET_CONTACT_NOT_ALLOWED'
                      ELSE 'ERR_MEET_SOLICITATION_NOT_ALLOWED' END),
  0, 'every blocked profile-surface vector raises its category''s error, so nothing is written');
SELECT is((SELECT count(*)::integer FROM vectors v
           WHERE v.surface IN ('first_name', 'bio', 'prompt', 'status', 'game_answer')
             AND v.action = 'hold' AND pg_temp.field_outcome(v.body, v.surface) <> 'held'),
  0, 'every held profile-surface vector is written as held');
SELECT is(private.meet_screen_field_verdict('JSS3 student, love music', 'NG', 'bio') -> 'labels' -> 0,
  '{"review": "text", "surface": "bio", "category": "underage", "rule_keys": ["school_class"]}'::jsonb,
  'and its label carries the surface, the category and the rule, never the words');
SELECT is(pg_temp.field_outcome('Foodie, football fan, Lagos born', 'bio'), 'clean',
  'an innocent bio is clean');

-- ---------------------------------------------------------------------------
-- The rules are data. The number, email, link and handle rules are not in the table, so a table
-- emptied by mistake still keeps contact details out; what it holds can be retired, and a
-- country's own rule applies there and nowhere else.
-- ---------------------------------------------------------------------------
UPDATE public.meet_text_rules SET active = false;
SELECT is(private.meet_screen_text('sugar daddy wanted', 'NG', 'message') ->> 'action', 'allow',
  'a retired term no longer matches');
SELECT is(private.meet_screen_text('call 0803 123 4567', 'NG', 'message') ->> 'action', 'block',
  'a phone number still blocks with every rule retired');
SELECT is(private.meet_screen_text('ada.obi@gmail.com', 'NG', 'message') ->> 'action', 'block',
  'and so does an email');
UPDATE public.meet_text_rules SET active = true;
INSERT INTO public.meet_text_rules (country_code, key, category, match_kind, match_terms, action,
                                    surfaces)
VALUES ('GH', 'pgtap_local_term', 'scam', 'term', ARRAY['momo pin'], 'block', ARRAY['message']);
SELECT is(private.meet_screen_text('send your momo pin', 'GH', 'message') ->> 'category', 'scam',
  'a country rule applies in its country');
SELECT is(private.meet_screen_text('send your momo pin', 'NG', 'message') ->> 'action', 'allow',
  'and only there');
SELECT throws_ok($$INSERT INTO public.meet_text_rules (key, category, match_kind, match_terms,
                     action, surfaces)
                   VALUES ('pgtap_regex', 'scam', 'term', ARRAY['.*'], 'block', ARRAY['message'])$$,
  '23514', NULL, 'a term is words, never a regular expression');
SELECT throws_ok($$INSERT INTO public.meet_text_rules (key, category, match_kind, match_terms,
                     action, surfaces)
                   VALUES ('pgtap_hold_platform', 'platform', 'platform', ARRAY['myspace'], 'hold',
                           ARRAY['message'])$$,
  '23514', NULL, 'a platform word blocks next to a handle and nothing else');
UPDATE public.meet_number_words SET active = false WHERE language = 'ha';
SELECT is(private.meet_screen_text('tara tara tara daya biyu uku hudu', 'NG', 'message')
            ->> 'action', 'allow', 'a retired number word no longer counts');
UPDATE public.meet_number_words SET active = true WHERE language = 'ha';

-- ---------------------------------------------------------------------------
-- Configuration bounds, and failing closed (D2, OD-40): nothing returns `allow` without every
-- rule having run.
-- ---------------------------------------------------------------------------
UPDATE public.remote_config SET value = jsonb_set(value, '{min_digits}', '3')
WHERE key = 'meet.contact_filter' AND country_code IS NULL;
SELECT is(private.meet_screen_text('I am 25 and 30', 'NG', 'message') ->> 'action', 'allow',
  'min_digits cannot be set below six');
UPDATE public.remote_config SET value = jsonb_set(value, '{min_digits}', '20')
WHERE key = 'meet.contact_filter' AND country_code IS NULL;
SELECT ok(private.meet_screen_text('08031234567', 'NG', 'message') -> 'rule_keys' ? 'ng_mobile',
  'nor above nine, and a Nigerian mobile is named by its shape whatever the threshold');
UPDATE public.remote_config SET value = jsonb_set(value, '{min_digits}', '"seven"')
WHERE key = 'meet.contact_filter' AND country_code IS NULL;
SELECT throws_ok($$SELECT private.meet_screen_text('hello', 'NG', 'message')$$,
  '22P02', NULL, 'a configuration it cannot read is an error, not an allow: the send aborts');
UPDATE public.remote_config SET value = jsonb_set(value, '{min_digits}', '7')
WHERE key = 'meet.contact_filter' AND country_code IS NULL;
SELECT throws_ok(format('SELECT private.meet_screen_text(%L, %L, %L)', repeat('a', 4001), 'NG',
                        'message'),
  '22023', 'ERR_INVALID_ARGUMENT', 'text too long to screen is refused, not waved through');
SELECT throws_ok($$SELECT private.meet_screen_text('hi', 'NG', 'email')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'an unknown surface is refused');
SELECT is((SELECT count(*)::integer FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = 'private' AND p.proname IN ('meet_screen_text', 'meet_digit_runs',
                                                         'meet_normalise_text',
                                                         'meet_screen_outgoing')
             AND p.prosrc ~* 'exception\s+when'),
  0, 'no exception handler anywhere in the filter: an error always reaches the caller');

-- ---------------------------------------------------------------------------
-- Nothing here is a client's to read: a filter whose terms can be read teaches evasion.
-- ---------------------------------------------------------------------------
SELECT ok(NOT has_table_privilege('authenticated', 'public.meet_text_rules', 'SELECT')
          AND NOT has_table_privilege('anon', 'public.meet_text_rules', 'SELECT')
          AND NOT has_table_privilege('service_role', 'public.meet_text_rules', 'SELECT'),
  'meet_text_rules is read by functions alone');
SELECT ok(NOT has_table_privilege('authenticated', 'public.meet_number_words', 'SELECT')
          AND NOT has_table_privilege('authenticated', 'private.meet_digit_tails', 'SELECT'),
  'and so are the number words and the tails');
SELECT ok(NOT has_function_privilege('authenticated',
            'private.meet_screen_text(text, character, text, uuid, uuid)', 'EXECUTE')
          AND NOT has_function_privilege('authenticated',
            'private.meet_screen_outgoing(uuid, uuid, text, text)', 'EXECUTE'),
  'and no client can run the filter to probe it');

SELECT * FROM finish();
ROLLBACK;
