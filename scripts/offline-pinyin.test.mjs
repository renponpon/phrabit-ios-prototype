import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { runInNewContext } from "node:vm";

const moduleFrom = name => runInNewContext(readFileSync(new URL("../native/ios/" + name + ".js", import.meta.url), "utf8"));
const rules = moduleFrom("OfflineTrial/Meaning")(moduleFrom("OfflineLab/Quality"));
const review = (target, raw, source = "確認") => JSON.parse(rules.review(source, "zh", target, raw));
const read = (target, raw) => review(target, raw).reading.text;

test("spoken negatives change only in aligned fourth-tone contexts, never the meaning", () => {
  const source = "今日は遠慮しておくけど、また誘ってね。";
  const target = "今天我就不去了，不过下次再邀请我吧。";
  const raw = "jīn tiān wǒ jiù bù qù le bù guò xià cì zài yāo qǐng wǒ ba";
  const result = review(target, raw.normalize("NFD"), source);
  assert.equal(result.topic, null);
  assert.deepEqual(result.reading, { text: raw.replaceAll("bù", "bú"), changes: 2, uncertain: [] });
  assert.equal(review(target, result.reading.text, source).reading.changes, 0);
  assert.equal(read("他不去。", "tā bù qù"), "tā bú qù");
  assert.equal(read("不會", "bù huì"), "bú huì");
  assert.equal(read("不去", "bù"), null);
  for (const [text, sound] of [["不，去", "bù, qù"], ["不去", "bù, qù"], ["不去", "bù qǔ"],
      ["去不去", "qù bu qù"], ["进不去", "jìn bu qù"], ["他不来", "tā bù lái"],
      ["不是不是", "bú shì bu shì"], ["不，去", "bù qù"]]) assert.equal(read(text, sound), sound, text);
});

test("aligned clock digits affect readings only; swapped, partial or ambiguous numbers stay blocked", () => {
  const source = "3時じゃなくて、4時に集合しよう。";
  const reading = "bù shì3diǎn, 4diǎn jí hé ba.";
  const result = review("不是3点，4点集合吧。", reading, source);
  assert.equal(result.topic, null);
  assert.equal(result.reading.text, "bú shì sān diǎn, sì diǎn jí hé ba.");
  assert.equal(review("不是4点，3点集合吧。", "bù shì4diǎn, 3diǎn jí hé ba.", source).topic, "unsafe");
  assert.equal(read("１２點半", "12diǎn bàn"), "shí èr diǎn bàn");
  assert.equal(read("23点见", "23diǎn jiàn"), "èr shí sān diǎn jiàn");
  for (const [text, raw] of [["3点，4点", "4diǎn, 3diǎn"], ["3点", "3fēn"], ["03点", "03diǎn"],
      ["3.5点", "3.5diǎn"], ["24点", "24diǎn"], ["第3点", "dì3diǎn"], ["3点", "3diǎn a"],
      ["3点，4点", "3diǎn"], ["3点", "3diǎn 4"], ["3点5分", "3diǎn5fēn"]]) assert.equal(read(text, raw), null, text);
});

test("Shelf and umbrella translations keep the original wording and align simulated readings", () => {
  const shelf = "あの棚は下から四段目だけ空いています。";
  const tall = "帰る前に借りた高傘をフロントに返して。";
  const umbrella = "帰る前に借りた傘をフロントに返して。";
  for (const [source, target, raw, expected] of [
    [shelf, "那个架子只有从下往上数第四层是空的。",
      "nà ge jià zi zhī yǒu cóng xià wǎng shàng shù dì sì céng shì kōng de。",
      "nà ge jià zi zhǐ yǒu cóng xià wǎng shàng shǔ dì sì céng shì kōng de。"],
    [shelf, "那个架子从下面开始只有第4层空着哦。",
      "nà ge jià zǐ cóng xià miàn kāi shǐ zhī yǒu dì4céng kōng zháo o。",
      "nà ge jià zi cóng xià miàn kāi shǐ zhǐ yǒu dì sì céng kòng zhe o。"],
    [tall, "回去前把借的高伞还到前台哦。",
      "huí qù qián bǎ jiè de gāo sǎn hái dào qián tái o。",
      "huí qù qián bǎ jiè de gāo sǎn huán dào qián tái o。"],
    [tall, "回去前把借的高伞还给接待处哦。",
      "huí qù qián bǎ jiè de gāo sǎn hái gěi jiē dài chǔ o。",
      "huí qù qián bǎ jiè de gāo sǎn huán gěi jiē dài chù o。"],
    [umbrella, "请在回去前把借的伞还给前台。",
      "qǐng zài huí qù qián bǎ jiè de sǎn hái gěi qián tái。",
      "qǐng zài huí qù qián bǎ jiè de sǎn huán gěi qián tái。"],
    [umbrella, "回去前把借的雨伞还给接待处哦。",
      "huí qù qián bǎ jiè de yǔ sǎn hái gěi jiē dài chǔ o。",
      "huí qù qián bǎ jiè de yǔ sǎn huán gěi jiē dài chù o。"]
  ]) {
    assert.deepEqual(JSON.parse(rules.resolve(source, "zh")), {});
    const result = review(target, raw, source);
    assert.equal(result.topic, null, target);
    assert.equal(result.reading.text, expected, target);
    assert.deepEqual(result.reading.uncertain, []);
    const correct = target.includes("4") ? expected.replace("sì", "4") : expected;
    assert.deepEqual(review(target, correct, source).reading, { text: expected, changes: 0, uncertain: [] });
  }
});

test("only the reading expands a matching layer ordinal, including full-width digits", () => {
  assert.equal(read("那个架子从下面开始只有第４层空着哦。",
    "nà ge jià zi cóng xià miàn kāi shǐ zhǐ yǒu dì 4 céng kōng zhe o。".normalize("NFD")),
    "nà ge jià zi cóng xià miàn kāi shǐ zhǐ yǒu dì sì céng kòng zhe o。");
  for (const [digits, raw, expected] of [
    ["1", "dì1céng", "dì yī céng"],
    ["２", "dì 2 céng", "dì èr céng"],
    ["３", "dì３céng", "dì sān céng"],
    ["3", "dì ３ céng", "dì sān céng"],
    ["10", "dì10céng", "dì shí céng"],
    ["１２", "dì 12 céng", "dì shí èr céng"],
    ["20", "dì20céng", "dì èr shí céng"],
    ["47", "dì47céng", "dì sì shí qī céng"]
  ]) {
    assert.equal(read("只有第" + digits + "层空着哦", "zhǐ yǒu " + raw + " kōng zháo o"),
      "zhǐ yǒu " + expected + " kòng zhe o", digits);
  }
  assert.equal(read("从下往上数第５层", "cóng xià wǎng shàng shù dì5céng"), "cóng xià wǎng shàng shǔ dì wǔ céng");
  assert.equal(read("第三层是空的", "dì sān céng shì kòng de"), "dì sān céng shì kōng de");
  assert.equal(read("25分钟", "25fēn zhōng"), "èr shí wǔ fēn zhōng");
});

test("quantities, identifiers, fractions and inconsistent ordinal alignment stay hidden", () => {
  for (const [target, raw] of [
    ["3层", "3céng"], ["３米", "３mǐ"], ["第3号", "dì3hào"], ["编号A3", "biān hào A3"],
    ["第0层", "dì0céng"], ["第03层", "dì03céng"], ["第100层", "dì100céng"],
    ["第3.5层", "dì3.5céng"], ["第３．５层", "dì３．５céng"], ["第-3层", "dì-3céng"],
    ["第3层B", "dì3céng B"], ["第3层有2本书", "dì3céng yǒu 2běn shū"],
    ["第3层", "dì4céng"], ["第３层", "dì３"], ["第3层", "dì céng"], ["第3层", "3dì céng"],
    ["第3层", "dì céng3"], ["第3层", "dì.3céng"], ["第3层", "dì3mǐ"], ["第3层", "dì3céng a"],
    ["第3层空着哦", "dì3céng kōng o"], ["第3层，长", "dì3céng, zhǎng"]
  ]) assert.equal(read(target, raw), null, target + " / " + raw);
});

test("unseen vacancies and returns use nearby words, not the Japanese input", () => {
  assert.equal(read("那个座位空着吗", "nà ge zuò wèi kōng zháo má"), "nà ge zuò wèi kòng zhe ma");
  assert.equal(read("第四层还空着呢", "dì sì céng huán kōng zháo ne"), "dì sì céng hái kòng zhe ne");
  assert.equal(read("请把借来的书还到前台吧", "qǐng bǎ jiè lái de shū hái dào qián tái ba"),
    "qǐng bǎ jiè lái de shū huán dào qián tái ba");
  assert.equal(read("把借的折叠伞还给接待处吧", "bǎ jiè de zhé dié sǎn hái gěi jiē dài chǔ ba"),
    "bǎ jiè de zhé dié sǎn huán gěi jiē dài chù ba");
  assert.equal(read("将房卡还给接待处", "jiāng fáng kǎ hái gěi jiē dài chǔ"), "jiāng fáng kǎ huán gěi jiē dài chù");
  assert.equal(read("我还没把钥匙还到前台", "wǒ huán méi bǎ yào shi hái dào qián tái"),
    "wǒ hái méi bǎ yào shi huán dào qián tái");
});

test("conditional vacancies keep the reading aligned and confined to their clause", () => {
  const target = "如果有靠窗的座位空着的话，可以告诉我吗？";
  const raw = "rú guǒ yǒu kào chuāng de zuò wèi kōng zháo de huà， kě yǐ gào sù wǒ ma？";
  const expected = raw.replace("kōng zháo", "kòng zhe");
  assert.equal(read(target, raw), expected);
  assert.equal(read(target, expected), expected);
  assert.equal(read("座位還空著的話", "zuò wèi huán kōng zhù de huà"), "zuò wèi hái kòng zhe de huà");
  assert.equal(read("座位还空着的话", "zuò wèi huán kōng zháo de huà"), "zuò wèi hái kòng zhe de huà");
  assert.equal(read(target, raw.replace("zháo ", "")), null);
  assert.equal(read("座位，空着的话", "zuò wèi， kōng zhe de huà"), null);
  assert.equal(read("座位空着手", "zuò wèi kōng zhe shǒu"), null);
});

test("adverbial 还 stays hái and uncertain clauses cannot borrow a nearby reading", () => {
  assert.equal(read("他还在前台", "tā huán zài qián tái"), "tā hái zài qián tái");
  assert.equal(read("她还给我买了伞", "tā huán gěi wǒ mǎi le sǎn"), "tā hái gěi wǒ mǎi le sǎn");
  for (const [target, raw] of [
    ["还给接待处", "hái gěi jiē dài chù"], ["他还到前台问路", "tā hái dào qián tái wèn lù"],
    ["她还给前台打电话", "tā hái gěi qián tái dǎ diàn huà"],
    ["把伞收好，还给接待处打电话", "bǎ sǎn shōu hǎo, hái gěi jiē dài chù dǎ diàn huà"],
    ["把雨伞还给接待处登记", "bǎ yǔ sǎn hái gěi jiē dài chù dēng jì"],
    ["把书还到前台，重", "bǎ shū hái dào qián tái, zhòng"],
    ["把伞还到前台，还给接待处", "bǎ sǎn hái dào qián tái, hái gěi jiē dài chù"],
    ["空", "kōng"], ["空着手", "kōng zhe shǒu"], ["空着肚子", "kōng zhe dù zi"],
    ["第三层空着，空", "dì sān céng kōng zhe, kōng"]
  ]) assert.equal(read(target, raw), null, target);
});
