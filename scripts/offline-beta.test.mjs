import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { runInNewContext } from "node:vm";

const moduleFrom = name => runInNewContext(readFileSync(new URL("../native/ios/" + name + ".js", import.meta.url), "utf8"));
const rules = moduleFrom("OfflineTrial/Meaning")(moduleFrom("OfflineLab/Quality"));
const lessons = moduleFrom("OfflineTrial/StudyNotes");
const review = (source, text, raw = "", language = "zh") => JSON.parse(rules.review(source, language, text, raw));

test("reject a misleading quantity, viewpoint, speaker, place or refusal before saving", () => {
  for (const [source, bad, marker] of [
    ["お箸をもう一膳いただけますか？", "可以再给我一根筷子吗？", "一雙"],
    ["黒板の下から三行目が見えません。", "從黑板下面看不清第三行。", "倒數第三行"],
    ["明日何時に起こせばいいですか？", "明天幾點起床好呢？", "叫你"],
    ["マカオ半島からタイパへは、どの橋を渡るの？", "從澳門半島到臺巴，要過哪座橋？", "氹仔"],
    ["ガイドツアーは遠慮しておきます。自分のペースで見たいので。", "請不要帶導遊。", "不參加"]
  ]) {
    const result = review(source, bad, "", "traditional");
    assert.equal(result.topic, "unsafe");
    const [choice] = result.options;
    assert(choice.text.includes(marker));
    assert.equal(choice.reading.split(" ").length, choice.text.match(/\p{Script=Han}/gu).length);
    assert.notEqual(review(source, choice.text, "", "traditional").topic, "unsafe");
  }
  assert.equal(review("お箸を一膳返しました。", "我还了一根筷子。").options.length, 0);
  assert.notEqual(review("明日は何時に起きればいい？", "明天几点起床好呢？").topic, "unsafe");
  assert.notEqual(review("上から二行目", "從上面數第二行").topic, "unsafe");
  assert.notEqual(review("セナド広場に行く", "去議事亭前地").topic, "unsafe");
});

test("readings honor context, reject ambiguous digit and token alignment", () => {
  const read = (text, raw) => review("確認", text, raw).reading.text;
  assert.equal(read("对不起", "duì bù qǐ"), "duì bu qǐ");
  assert.equal(read("院子", "yuàn zǐ"), "yuàn zi");
  assert.equal(read("抽屜", "chōu tì"), "chōu ti");
  assert.equal(read("已经还了吗", "yǐ jīng hái le ma"), "yǐ jīng huán le ma");
  assert.equal(read("还在", "hái zài"), "hái zài");
  assert.equal(read("步行不到10分钟", "bù xíng bù dào10fēn zhōng"), "bù xíng bù dào shí fēn zhōng");
  assert.equal(read("25分鐘", "25fēn zhōng"), "èr shí wǔ fēn zhōng");
  assert.equal(read("15分钟", "51fēn zhōng"), null);
  assert.equal(read("15分钟", "fēn15zhōng"), null);
  assert.equal(read("1.5分钟", "1.5fēn zhōng"), null);
  assert.equal(read("10号", "10hào"), null);
});

test("all prepared phrases have complete study notes and no unverified language fallback", () => {
  for (const language of ["en", "zh", "traditional"]) {
    const phrases = JSON.parse(lessons.examples(language));
    assert.equal(new Set(phrases.map(item => item.source)).size, 9);
    for (const phrase of phrases) {
      assert.equal(phrase.language, language);
      assert.equal(phrase.note.confidence, "matched");
      assert(phrase.note.usage && phrase.note.reply && phrase.note.replyJapanese);
      assert.deepEqual(JSON.parse(lessons.explain(phrase.source, language, phrase.text)), phrase.note);
      if (language === "en") assert.equal(phrase.reading, null);
      else assert.equal(phrase.reading.split(" ").length, phrase.text.match(/\p{Script=Han}/gu).length);
    }
  }
  assert.deepEqual(JSON.parse(lessons.examples("other")), []);
});
