// The banks Flutterwave can pay into in Nigeria, for when it does not answer its own question:
// `GET /v3/banks/:country` refused every country with HTTP 400 on 2026-12-23, and a provider who
// cannot name a bank cannot be paid. Taken from the example answer in its OpenAPI specification
// (https://developer.flutterwave.com/api/v3/openapi.json, read 2026-12-23), without its test bank,
// the central bank's own account and a placeholder, and with stray spaces removed. The gateway's
// own answer always comes first, because nobody keeps this copy up to date.
//
// One bank a line, code|name.

import type { PayoutInstitution } from "./provider.ts";

const LINES = `
110005|3Line Card Management Limited
120001|9 Payment Service Bank
050005|Aaa Finance
090270|AB Microfinance Bank
070010|Abbey Mortgage Bank
090260|Above Only Microfinance Bank
090197|ABU Microfinance Bank
090424|Abucoop Microfinance Bank
090545|Abulesoro Microfinance Bank Ltd
090202|Accelerex Network
044|Access Bank
323|Access Money
100013|AccessMobile
090134|Accion Microfinance Bank
090483|Ada Microfinance Bank
090160|Addosser Microfinance Bank
090268|Adeyemi College Staff Microfinance Bank
090292|Afekhafe Microfinance Bank
090518|Afemai Microfinance Bank
100028|AG Mortgage Bank
090371|Agosasa Microfinance Bank
090608|Akpo Microfinance Bank
090531|Aku Microfinance Bank
090561|Akuchukwu Microfinance Bank Ltd
070025|Akwa Savings & Loans Limited
090133|AL-Barakah Microfinance Bank
090277|Al-Hayat Microfinance Bank
090259|Alekun Microfinance Bank
090297|Alert Microfinance Bank
090131|Allworkers Microfinance Bank
090548|Ally Microfinance Bank
090169|Alpha Kapital Microfinance Bank
090489|Alvana Microfinance Bank
090394|Amac Microfinance Bank
090180|AMJU Unique Microfinance Bank
090116|AMML MFB
090610|AMOYE MICROFINANCE BANK
090529|Ampersand Microfinance Bank
090476|Anchorage Microfinance Bank
090469|Aniocha Microfinance Bank
090143|Apeks Microfinance Bank
090376|Apple Microfinance Bank
090307|Aramoko Microfinance Bank
110011|Arca Payments
090282|Arise Microfinance Bank
401|ASO Savings and & Loans
090001|ASOSavings & Loans
090544|Aspire Microfinance Bank Ltd
090287|Assets Matrix Microfinance Bank
090473|Assets Microfinance Bank
090172|Astrapolaris Microfinance Bank
090451|Atbu Microfinance Bank
090264|Auchi Microfinance Bank
090600|AVE MARIA MICROFINANCE BANK LTD
090478|Avuenegbe Microfinance Bank
090540|Aztec Microfinance Bank
090188|Baines Credit Microfinance Bank
090563|Balera Microfinance Bank Ltd
090181|Balogun Fulani Microfinance Bank
090326|Balogun Gambari Microfinance Bank
090581|BANC CORP MICROFINANCE BANK
090425|Banex Microfinance Bank
090136|Baobab Microfinance Bank
090316|Bayero Microfinance Bank
090127|BC Kash Microfinance Bank
090413|Benysta Microfinance Bank
090615|Beststar Microfinance Bank
100052|Beta-Access Yello
090336|Bipc Microfinance Bank
090555|Bishopgate Microfinance Bank
090538|Blue Investments Microfinance Bank
090431|Bluewhales Microfinance Bank
090117|Boctrust Microfinance Bank
090444|Boi Mf Bank
090494|Boji Boji Microfinance Bank
090319|Bonghe Microfinance Bank
090395|Borgu Microfinance Bank
090508|Borno Renaissance Microfinance Bank
090501|Boromu Microfinance Bank
090454|Borstal Microfinance Bank
090176|Bosak Microfinance Bank
090148|Bowen Microfinance Bank
050006|Branch International Financial Services
070015|Brent Mortgage Bank
090293|Brethren Microfinance Bank
090393|BRIDGEWAY MICROFINANCE BANK
090308|Brightway Microfinance Bank
090568|Broadview Microfinance Bank Ltd
090512|Bubayero Microfinance Bank
110021|Bud Infrastructure Limited
090406|Business Support Microfinance Bank
090415|Calabar Microfinance Bank
090509|Capitalmetriq Swift Microfinance Bank
110023|Capricorn Digital
090445|Capstone Mf Bank
090472|Caretaker Microfinance Bank
090360|Cashconnect Microfinance Bank
090498|Catland Microfinance Bank
090562|Cedar Microfinance Bank Ltd
100005|Cellulant
317|Cellulant
110012|Cellulant Pssp
090154|CEMCS Microfinance Bank
000028|Central Bank Of Nigeria
303|ChamsMobile
090397|Chanelle Bank
090523|Chase Microfinance Bank
090440|Cherish Microfinance Bank
090416|Chibueze Microfinance Bank
090141|Chikum Microfinance Bank
090490|Chukwunenye Microfinance Bank
090480|Cintrust Microfinance Bank
090144|CIT Microfinance Bank
023|CitiBank
090343|Citizen Trust Microfinance Bank Ltd
090511|Cloverleaf Microfinance Bank
090254|Coalcamp Microfinance Bank
090374|Coastline Microfinance Bank
090530|Confidence Microfinance Bank Ltd
090553|Consistent Trust Microfinance Bank Ltd
090130|Consumer Microfinance Bank
100032|Contec Global Infotech Limited (NowNow)
070021|Coop Mortgage Bank
090365|Corestep Microfinance Bank
060001|Coronation Merchant Bank
559|Coronation Merchant Bank
050001|County Finance Ltd
070006|Covenant Microfinance Bank
551|Covenant Microfinance Bank
090159|Credit Afrique Microfinance Bank
090611|Creditville Microfinance Bank
090526|Crescent Microfinance Bank
090429|Crossriver Microfinance Bank
110017|Crowdforce
090414|Crutech Microfinance Bank
110014|Cyberspace Limited
090391|Davodani Microfinance Bank
090167|Daylight Microfinance Bank
070023|Delta Trust Mortgage Bank
063|Diamond Bank
050013|Dignity Finance
090470|DOT MICROFINANCE BANK
090156|e-Barcs Microfinance Bank
090294|Eagle Flight Microfinance Bank
100021|Eartholeum
302|Eartholeum
090427|Ebsu Microfinance Bank
050|Ecobank Plc
100008|Ecobank Xpress Account
100030|EcoMobile
307|EcoMobile
090310|Edfin Microfinance Bank
090556|Egwafin Microfinance Bank Ltd
090389|Ek-Reliable Microfinance Bank
090552|Ekimogun Microfinance Bank
090097|Ekondo MFB
090273|Emeralds Microfinance Bank
090114|Empire trust MFB
000033|ENaira
050012|Enco Finance
090539|Enrich Microfinance Bank
000019|Enterprise Bank
084|Enterprise Bank
090189|Esan Microfinance Bank
090166|Eso-E Microfinance Bank
100006|eTranzact
306|eTranzact
090304|Evangel Microfinance Bank
090332|Evergreen Microfinance Bank
090572|Ewt Microfinance Bank
090541|Excellent Microfinance Bank
090328|Eyowo MFB
090551|Fairmoney Microfinance Bank Ltd
090330|Fame Microfinance Bank
050009|FAST CREDIT
090179|FAST Microfinance Bank
090107|FBN Mortgages Limited
100014|FBNMobile
309|FBNMobile
060002|FBNQUEST Merchant Bank
100031|FCMB Easy Account
090409|Fcmb Microfinance Bank
090290|Fct Microfinance Bank
090398|Federal Polytechnic Nekede Microfinance Bank
090318|Federal University Dutse Microfinance Bank
090298|Federalpoly Nasarawamfb
090482|FEDETH MICROFINANCE BANK
100001|FET
314|FET
050002|Fewchore Finance Company Limited
090153|FFS Microfinance Bank
070026|Fha Mortgage Bank Ltd
070|Fidelity Bank
100019|Fidelity Mobile
318|Fidelity Mobile
090126|Fidfund Microfinance Bank
090507|Fims Microfinance Bank
608|FINATRUST MICROFINANCE BANK
090400|Finca Microfinance Bank
090366|Firmus MFB
110004|First Apple Limited
011|First Bank of Nigeria
214|First City Monument Bank
070014|First Generation Mortgage Bank
090479|First Heritage Microfinance Bank
090163|First Multiple Microfinance Bank
090285|First Option Microfinance Bank
090164|First Royal Microfinance Bank
090575|Firstmidas Microfinance Bank Ltd
090614|FLOURISH MFB
110002|Flutterwave Technology Solutions Limited
090521|Foresight Microfinance Bank
070002|Fortis Microfinance Bank
501|Fortis Microfinance Bank
100016|FortisMobile
308|FortisMobile
090486|Fortress Microfinance Bank
601|FSDH
400001|FSDH Merchant Bank
090145|Fullrange Microfinance Bank
050010|FUNDQUEST FINANCIAL SERVICES LTD
090438|Futminna Microfinance Bank
090158|Futo Microfinance Bank
090591|Gabsyn Microfinance Bank
090484|Garki Microfinance Bank
090168|Gashua Microfinance Bank
070009|Gateway Mortgage Bank
090579|Gbede Microfinance Bank
090475|Giant Stride Microfinance Bank
090621|GIDAUNIYAR ALHERI MICROFINANCE BANK
090411|Giginya Microfinance Bank
090186|Girei Microfinance Bank
090441|Giwa Microfinance Bank
103|Globus Bank
090278|Glory Microfinance Bank
090408|Gmb Microfinance Bank
090574|GOLDMAN MICROFINANCE BANK
090586|GOMBE MICROFINANCE BANK LTD
100022|GoMoney
090467|Good Neighbours Microfinance Bank
090495|GOODNEWS MFB
090122|Gowans Microfinance Bank
090335|Grant MF Bank
090550|Green Energy Microfinance Bank Ltd
090599|Greenacres MFB
090178|GreenBank Microfinance Bank
090269|Greenville Microfinance Bank
060004|Greenwich Merchant Bank
090195|Grooming Microfinance Bank
058|GTBank Plc
090385|Gti Microfinance Bank
100009|GTMobile
315|GTMobile
090500|Gwong Microfinance Bank
090147|Hackman Microfinance Bank
070017|Haggai Mortgage Bank Limited
090291|Halacredit Microfinance Bank
090121|Hasal Microfinance Bank
090363|Headway Microfinance Bank
100017|Hedonmark
324|Hedonmark
030|Heritage
090418|Highland Microfinance Bank
070024|Homebase Mortgage
120002|Hopepsb
090598|IBA MFB
090439|Ibeto Microfinance Bank
090118|IBILE Microfinance Bank
090532|Ibolo Micorfinance Bank Ltd
090519|Ibom Fadama Microfinance Bank
090488|Ibu-Aje Microfinance
090520|Ic Globalmicrofinance Bank
090546|Ijebu-Ife Microfinance Bank Ltd
090324|Ikenne Microfinance Bank
090279|Ikire Microfinance Bank
090536|Ikoyi-Osun Microfinance Bank
090571|Ilaro Poly Microfinance Bank Ltd
090370|Ilasan Microfinance Bank
090350|Illorin Microfinance Bank
090430|Ilora Microfinance Bank
090258|Imo State Microfinance Bank
090417|Imowo Microfinance Bank
100024|Imperial Homes Mortgage Bank
415|Imperial Homes Mortgage Bank
090157|Infinity Microfinance Bank
070016|Infinity Trust Mortgage Bank
100029|Innovectives Kesh
090434|Insight Microfinance Bank
100027|Intellifin
090386|Interland Microfinance Bank
110010|Interswitch Financial Inclusion Services (Ifis)
110003|Interswitch Limited
090493|Iperu Microfinance Bank
090149|IRL Microfinance Bank
090377|Isaleoyo Microfinance Bank
090428|Ishie Microfinance Bank
090584|ISLAND MICROFINANCE BANK
090353|Isuofia Microfinance Bank
090211|Itex Integrated Services Limited
090578|Iwade Microfinance Bank Ltd
090543|Iwoama Microfinance Bank
090570|Iyamoye Microfinance Bank Ltd
090337|Iyeru Okin Microfinance Bank Ltd
090620|Iyin Ekiti MFB
090421|Izon Microfinance Bank
301|JAIZ Bank
090352|Jessefield Microfinance Bank
402|Jubilee Life Mortgage Bank
090003|Jubilee-Life Mortgage Bank
110008|Kadick Integration Limited
090320|Kadpoly Microfinance Bank
090592|KANO POLY MFB
090554|Kayvee Microfinance Bank
090549|Kc Microfinance Bank
090191|KCMB Microfinance Bank
100015|Kegow
100036|Kegow(Chamsmobile)
090602|KENECHUKWU MICROFINANCE BANK
082|Keystone Bank
090487|Kingdom College Microfinance Bank
090606|KKU Microfinance Bank
090299|Kontagora Microfinance Bank
110022|Koraypay
090380|Kredi Money Microfinance Bank
090267|Kuda
090450|Kwasu Mf Bank
090155|La Fayette Microfinance Bank
070012|Lagos Building Investment Company
090422|Landgold Microfinance Bank
090177|Lapo Microfinance Bank
090271|Lavender Microfinance Bank
110044|Leadremit Limited
090372|Legend Microfinance Bank
090420|Letshego MFB
090557|Lifegate Microfinance Bank Ltd
090477|Light Microfinance Bank
090435|Links Microfinance Bank
090537|Lobrem Microfinance Bank
000029|Lotus Bank
090265|Lovonus Microfinance Bank
100035|M36
090623|Mab Allianz MFB
090603|Macrod MFB
090323|Mainland Microfinance Bank
090171|Mainstreet Microfinance Bank
090465|Maintrust Microfinance Bank
090174|Malachy Microfinance Bank
090383|Manny Microfinance bank
090410|Maritime Microfinance Bank
090423|MAUTECH Microfinance Bank
090321|Mayfair Microfinance Bank
070019|Mayfresh Mortgage Bank
090612|Medef Microfinance Bank
090280|Megapraise Microfinance Bank
090432|Memphis Microfinance Bank
090589|Mercury MFB
090275|Meridian Microfinance Bank
090528|Mgbidi Microfinance Bank
090587|Microbiz Microfinance Bank
110018|Microsystems Investment And Development Limited
090113|Microvis Microfinance Bank
090192|Midland Microfinance Bank
090281|Mint-Finex MICROFINANCE BANK
090455|MKOBO MICROFINANCE BANK LTD
100011|Mkudi
313|Mkudi
090362|Molusi Microfinance Bank
120003|Momo Psb
090462|Monarch Microfinance Bank
120005|Money Master Psb
090129|Money Trust Microfinance Bank
100020|MoneyBox
325|MoneyBox
090405|Moniepoint Microfinance Bank
090448|Moyofade Mf Bank
090392|Mozfin Microfinance Bank
090190|Mutual Benefits Microfinance Bank
090151|Mutual Trust Microfinance Bank
090152|Nagarta Microfinance Bank
090349|Nasarawa Microfinance Bank
090263|Navy Microfinance Bank
090128|Ndiorah Microfinance Bank
090329|Neptune Microfinance Bank
110025|Netapps Technology Limited
090205|New Dawn Microfinance Bank
090378|New Golden Pastures Microfinance Bank
090108|New Prudential Bank
050004|Newedge Finance Ltd
110019|Nibssussd Payments
090459|Nice Microfinance Bank
090505|Nigeria Prisonsmicrofinance Bank
090194|NIRSAL Microfinance Bank
090535|Nkpolu-Ust Microfinance
110028|Nomba Financial Services Limited
060003|Nova Merchant Bank
070001|NPF MicroFinance Bank
552|NPF MicroFinance Bank
090491|Nsuk Microfinance Bank
090516|Numo Microfinance Bank
090364|Nuture Microfinance Bank
090399|Nwannegadi Microfinance Bank
090437|Oakland Microfinance Bank
090345|Oau Microfinance Bank Ltd
090333|Oche Microfinance Bank
090576|Octopus Microfinance Bank Ltd
090119|Ohafia Microfinance Bank
090527|Ojokoro Microfinance Bank
090565|Oke-Aro Oredegbe Microfinance Bank Ltd
090161|Okpoga Microfinance Bank
090566|Okuku Microfinance Bank Ltd
090272|Olabisi Onabanjo University Microfinance Bank
090468|Olofin Owena Microfinance Bank
090404|Olowolagba Microfinance Bank
090471|Oluchukwu Microfinance Bank
090460|Oluyole Microfinance Bank
090295|Omiye Microfinance Bank
990|Omoluabi Mortgage Bank
070007|Omoluabi savings and loans
100026|One Finance
100004|Opay
000036|Optimus Bank
090492|Oraukwu Microfinance Bank
090588|Orisun MFB
090567|Orokam Microfinance Bank Ltd
090396|Oscotech Microfinance Bank
090456|Ospoly Microfinance Bank
090580|Otech Microfinance Bank Ltd
090542|Otuo Microfinance Bank Ltd
327|Pagatech
070008|Page Financials
560|Page MFBank
090497|Palmcoast Microfinance Bank
100033|PALMPAY
000030|Parallex Bank
090390|Parkway Mf Bank
100003|Parkway-ReadyCash
526|Parralex
090004|Parralex Microfinance bank
090317|PatrickGold Microfinance Bank
110001|PayAttitude Online
329|PayAttitude Online
305|Paycom
110006|Paystack Payments Limited
090402|Peace Microfinance Bank
090137|PecanTrust Microfinance Bank
090379|Peniel Micorfinance Bank Ltd
090196|Pennywise Microfinance Bank
090135|Personal Trust Microfinance Bank
090165|Petra Microfinance Bank
090289|Pillar Microfinance Bank
070013|Platinum Mortgage Bank
076|Polaris Bank
090534|Polyibadan Microfinance Bank
090296|Polyuwanna Microfinance Bank
090412|Preeminent Microfinance Bank
000031|PremiumTrust Bank
090274|Prestige Microfinance Bank
090481|Prisco Microfinance Bank
090499|Pristine Divitis Microfinance Bank
090503|Projects Microfinance Bank
101|ProvidusBank PLC
090303|Purplemoney Microfinance Bank
110013|Qr Payments
090569|Qube Microfinance Bank Ltd
090261|Quickfund Microfinance Bank
090496|Radalpha Microfinance Bank
090170|Rahama Microfinance Bank
502|Rand merchant Bank
090616|RAYYAN Microfinance Bank
311|ReadyCash (Parkway)
070011|Refuge Mortgage Bank
090125|Regent Microfinance Bank
090463|Rehoboth Microfinance Bank
090173|Reliance Microfinance Bank
090198|RenMoney Microfinance Bank
090322|Rephidim Microfinance Bank
110024|Resident Fintech Limited
090132|Richway Microfinance Bank
090433|Rigo Microfinance Bank
090515|Rima Growth Pathway Microfinance Bank
090443|Rima Microfinance Bank
090547|Rockshield Microfinance Bank
090138|Royal Exchange Microfinance Bank
090286|Safe Haven MFB
090485|Safegate Microfinance Bank
090006|SafeTrust
403|SafeTrust Mortgage Bank
090140|Sagamu Microfinance Bank
050003|Sagegrey Finance Limited
090513|Seap Microfinance Bank
090112|Seed Capital Microfinance Bank
090369|Seedvest Microfinance Bank
090502|Shalom Microfinance Bank
090401|Shepherd Trust Microfinance Bank
090559|Shield Microfinance Bank Ltd
090558|Shongom Microfinance Bank Ltd
000034|SIGNATURE BANK
050008|SIMPLE FINANCE LIMITED
090449|Sls Mf Bank
120004|Smartcash Payment Service Bank
090573|Snow Microfinance Bank
090506|Solid Allianze Microfinance Bank
090524|Solidrock Microfinance Bank
090325|Sparkle
110026|Spay Business
090436|Spectrum Microfinance Bank
100007|Stanbic IBTC @ease wallet
221|Stanbic IBTC Bank
304|Stanbic Mobile Money
068|Standard Chartered Bank
090182|Standard Microfinance Bank
090162|Stanford Microfinance Bak
090583|STATESIDE MFB
070022|Stb Mortgage Bank
090262|Stellas Microfinance Bank
232|Sterling Bank
326|Sterling Mobile
090340|Stockcorp Microfinance Bank
090305|Sulsap Microfinance Bank
090302|Sunbeam Microfinance Bank
100|SunTrust Bank
090446|Support Mf Bank
090564|Supreme Microfinance Bank Ltd
100023|TagPay
328|TagPay
000026|Taj Bank Limited
080002|Tajwallet
090560|TANADI MFB (CRUST)
090426|Tangerine Bank
090593|TASUED MICROFINANCE BANK LTD
090115|TCF MFB
90115|TCF MFB
110007|TeamApt
100010|TeasyMobile
319|TeasyMobile
050007|Tekla Finance Ltd
090373|Tf Microfinance Bank
090283|Thrive Microfinance Bank
000025|Titan Trust Bank
100039|Titan-Paystack
090613|Total Trust Microfinance Bank
090146|Trident Microfinance Bank
050014|TRINITY FINANCIAL SERVICES LIMITED
090525|Triple A Microfinance Bank
090327|Trust Microfinance Bank
523|Trustbond
090005|Trustbond Mortgage Bank
090276|Trustfund Microfinance Bank
090315|U And C Microfinance Bank
090403|Uda Microfinance Bank
090517|Uhuru Microfinance Bank
090609|Ummah Microfinance Bank
090514|Umuchinemere Procredit Microfinance Bank
090510|Umunnachi Microfinance Bank
090331|Unaab Microfinance Bank
090266|Uniben Microfinance Bank
090193|Unical Microfinance Bank
090461|Uniibadan Microfinance Bank
090452|Unilag Microfinance Bank
090341|Unilorin Microfinance Bank
090464|Unimaid Microfinance Bank
032|Union Bank
033|United Bank for Africa
215|Unity Bank
090338|Uniuyo Microfinance Bank
090251|UNN MFB
090453|Uzondu Mf Bank
110015|Vas2Nets Limited
110009|Venture Garden Nigeria Limited
090474|Verdant Microfinance Bank
090123|Verite Microfinance Bank
090110|VFD Micro Finance Bank
090150|Virtue Microfinance Bank
090139|Visa Microfinance Bank
100012|VTNetworks
320|VTNetworks
090590|WAYA MICROFINANCE BANK LTD
035|Wema Bank
090120|Wetland Microfinance Bank
090419|Winview Bank
110029|Woven Finance
090201|Xpress Payments
090124|Xslnce Microfinance Bank
090466|Yct Microfinance Bank
110027|Yello Digital Financial Services
090142|Yes Microfinance Bank
090252|Yobe Microfinance Bank
057|Zenith Bank
100018|ZenithMobile
322|ZenithMobile
090504|Zikora Microfinance Bank
100025|Zinternet Nigera Limited
100034|Zwallet
`;

export const NIGERIAN_BANKS: readonly PayoutInstitution[] = LINES.trim().split("\n").map((line) => {
  const [code, name] = line.split("|");
  return { code, name, rail: "bank" as const };
}).sort((a, b) => a.name.localeCompare(b.name));
