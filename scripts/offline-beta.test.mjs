import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { runInNewContext } from "node:vm";

const moduleFrom = name => runInNewContext(readFileSync(new URL("../native/ios/" + name + ".js", import.meta.url), "utf8"));
const rules = moduleFrom("OfflineTrial/Meaning")(moduleFrom("OfflineLab/Quality"));
const lessons = moduleFrom("OfflineTrial/StudyNotes");
const review = (source, text, raw = "", language = "zh") => JSON.parse(rules.review(source, language, text, raw));
const resolve = (source, language = "zh") => JSON.parse(rules.resolve(source, language));

test("time corrections preserve which hour was rejected, not just the two numbers", () => {
  const source = "集合は午後３時じゃなくて４時です。";
  for (const target of ["不是下午三点集合，是四点。", "下午四点集合，不是三点。", "不是3点而是4点。"]) {
    assert.equal(review(source, target).topic, null, target);
  }
  for (const target of ["不是下午四点集合，是三点。", "下午三点集合，不是四点。", "不是４点而是３点。"]) {
    assert.equal(review(source, target).topic, "unsafe", target);
  }
  for (const target of ["下午三点和四点集合。", "下午三点集合。", "不是三点，是五点。"]) {
    assert.equal(review(source, target).topic, "time", target);
  }
  assert.equal(review("二時ではなく十時です。", "是兩點，不是十點。", "", "traditional").topic, "unsafe");
  assert.equal(review("２時ではなくて１２時です。", "不是两点，是十二点。").topic, null);
  assert.equal(review("３時から４時までです。", "从三点到四点。").topic, null);
  assert.equal(review("休憩は３時間ではなく４時間です。", "休息时间是四个小时。").topic, null);
  assert.equal(review(source, "Four, not three.", "", "en").topic, null);
});

test("declining now and asking for another invitation retains explicit review", () => {
  for (const target of ["今天我参加不了，下次再叫我吧。", "今天可以参加。"]) {
    const decision = review("今日は参加できません。また今度誘ってください。", target);
    assert.equal(decision.topic, "invitation");
    assert.match(decision.prompt, /今回は参加できない.*次はまた誘って/u);
  }
});

test("a present refusal and a request to be invited again must both match", () => {
  const today = "今日は遠慮しておくけど、また誘ってね。";
  const casual = "今天我就先不去了，不过下次再约我吧。";
  for (const [source, translation] of [
    [today, casual],
    ["私は今日は遠慮しておくけど、また誘ってね。", "我今天就不去了，不过下次再约我吧。"],
    ["今日は、遠慮します。また今度誘ってください。", "今天我不参加了。下次请再邀请我吧！"],
    ["今回は遠慮しとくけどまた誘ってね", "我这次就不去了，下次再约我吧。"]
  ]) {
    const decision = review(source, translation);
    assert.equal(decision.topic, null, translation);
    assert.equal(decision.prompt, null);
    assert.deepEqual(decision.options, []);
    assert.deepEqual(resolve(source), {});
  }
  const formal = review("私は今日はそのお誘いは遠慮しておくけど、また誘ってね。",
    "我今天就不接受那个邀请了，不过下次再邀请我吧。");
  assert.equal(formal.topic, "invitation");
  assert.match(formal.prompt, /不接受/);
  for (const text of [
    "今天我就先不去了。", "下次再邀请我吧。", "今天我就去了，下次再约我吧。",
    "你今天就先不去了，下次再约我吧。", "明天我就先不去了，下次再约我吧。",
    "这次我就先不去了，下次再约我吧。", "今天我还没决定，下次再约我吧。",
    "今天我不是不去了，下次再约我吧。", "今天我就不去了，下次我再约你吧。",
    "今天我就不去了，下次再约她吧。", "今天我就不去了，下次别再约我吧。",
    "今天我就不去了，下次不要再邀请我了。", "今天我就不去了，今天再约我吧。",
    "今天我就不去了，下次再约我吧？", "今天我就不去了，下次再约我吧。我会去的。",
    "他说今天我就不去了，下次再约我吧。", "今天我就不去了，下次再约我吧，别当真。"
  ]) assert.ok(review(today, text).topic, text);
  for (const source of ["今日は遠慮しておくけどまた誘ってね？", "今日は遠慮しておくけどまた誘ってほしくない。",
    "今日は遠慮しておくけどまた誘ってねと彼女は言った。", "今日は遠慮しておくけど明日また誘ってね。",
    "今日は遠慮しないで、また誘ってね。", "今日は遠慮しておくけど次は私から誘うよ。"]) {
    assert.ok(review(source, casual).topic, source);
  }
});

test("an omitted speaker needs both a precise refusal and an invitation addressed to me", () => {
  const source = "今日は遠慮しておくけど、また誘ってね。";
  const translation = "今天就先不去了，不过下次再约我吧。";
  const reading = "jīn tiān jiù xiān bú qù le, bú guò xià cì zài yuē wǒ ba.";
  const result = review(source, translation, reading);
  assert.equal(result.topic, null);
  assert.equal(result.reading.text, reading);
  assert.equal(review(source, translation, "jīn tiān").reading.text, null);
  assert.equal(review("今回は遠慮します。また誘ってください。", "这次就先不参加了。下次请再邀请我吧！").topic, null);

  for (const text of [
    "今天就先不去了。", "今天先不客气了，下次再邀请吧。", "今天我就不客气了。再邀请我哦。",
    "今天就先不客气了，不过下次再约我吧。", "今天就先去了，下次再约我吧。",
    "今天就先不去了，下次再约吧。", "今天就先不去了，下次我再约你吧。",
    "今天就先不去了，不过下次别再约我吧。", "今天就先不去了，下次再约他吧。",
    "今天就先不去了，下次再约我吧？", "今天就先不去了，下次再约我吧。其实我会去。",
    "明天就先不去了，下次再约我吧。", "今天你就先不去了，下次再约我吧。",
    "今天就先不去了，明天再约我吧。", "今天不去了，下次再约我吧。"
  ]) assert.ok(review(source, text).topic, text);
  for (const other of ["今回は遠慮しておくけど、また誘ってね。", "今日は遠慮しておくけどまた誘ってね？",
    "今日は遠慮しておくけど次は私から誘うよ。", "今日は参加できません。また今度誘ってください。"]) {
    assert.ok(review(other, translation).topic, other);
  }
});

test("declining an invitation: match both events, not individual words", () => {
  const source = "今日は遠慮しておくけど、また誘ってね。";
  const translation = "今天我先不去了，不过下次再叫我吧。";
  const reading = "jīn tiān wǒ xiān bú qù le, bú guò xià cì zài jiào wǒ ba.";
  const result = review(source, translation, reading);
  assert.equal(result.topic, null);
  assert.equal(result.reading.text, reading);
  assert.equal(review(source, translation, "jīn tiān").reading.text, null);
  for (const [japanese, chinese] of [
    [source, "我今天就不去了。下回再叫上我吧！"],
    [source, "今天我先不去了不过下次再约我吧。"],
    ["今日は行かないけど、また誘ってね。", "今天我不去了，下次再叫我一起去吧。"],
    ["今回は参加しませんが、次回も私を誘ってください。", "这次我不参加了，下次请再邀请我。"],
    ["今回は参加を見送ります。また誘ってください。", "这次我先不参加了。下回再叫上我一起参加吧。"],
    ["今日はやめておくけど、また誘ってね。", "今天我就不去了，下次再约我吧。"],
    ["今日はぼくは遠慮しておく。また誘ってね。", "今天我不去了，下一次请再邀请我。"],
    ["僕は今回は遠慮します。また今度誘ってください。", "这次我先不参加了，请下次再约我。"],
    ["今回は遠慮しとくけど次も誘ってね。", "这次就先不去了，下次你再叫我吧。"]
  ]) assert.equal(review(japanese, chinese).topic, null, chinese);
  for (const text of [
    "今天我先去了，不过下次再叫我吧。", "今天我不一定去，不过下次再叫我吧。",
    "今天我先不去了，不过下次再叫我起床吧。", "今天我先不去了，不过下次再叫我老师吧。",
    "今天我先不去了，下次再叫我。", "今天我先不去了，下次再叫我去吧。",
    "今天我先不去了，下次再叫他一起去吧。", "今天我先不去了，下次再叫我一起去上班吧。",
    "今天我先不去了，不过下次再叫我去上班吧。", "今天我先不去了，不过下次我再叫你吧。",
    "今天我先不去了，不过下次别再叫我吧。", "今天我先不去了，不过下次再叫他吧。",
    "今天我先不去了，不过下次再叫我吧？", "今天我先不去了，不过下次再叫我吧。你也别来。",
    "今天你先不去了，不过下次再叫我吧。", "今天就先不客气了，下次再叫我吧。",
    "今天我先不去了，下次他再叫我吧。", "今天我先不去了，明天再叫我吧。",
    "今天我先不去了，不过下次再叫我，不用了。", "我今天先不去了，下次我再约你吧。",
    "今天我先不去了，叫我吧。", "下次再叫我吧。", "今天我先不去了。"
  ]) assert.ok(review(source, text).topic, text);
  for (const other of [
    "今日は遠慮しておくけど、次は私から誘うよ。", "今回は遠慮しておくけど、また誘ってね。",
    "今日は遠慮しておくけど、また誘わないでね。", "今日は遠慮しておくけど、また誘ってね？",
    "今日は行かないけど、また彼を誘ってね。", "今日は参加しませんが、次回は私が誘います。",
    "今日はやめておくけど、明日また誘ってね。", "今日は参加できないけど、また誘ってね。",
    "今日は遠慮しておくけど、また誘ってねと彼が言った。", "今日は参加できません。また誘ってください。"
  ]) assert.ok(review(other, translation).topic, other);
});

test("clear requests never show a misleading translation or need confirmation", () => {
  for (const [source, chinese, traditional, english, reading] of [
    ["お箸をもう１膳いただけますか？", "可以再给我一双筷子吗？", "可以再給我一雙筷子嗎？",
      "Could I have another pair of chopsticks?", "kě yǐ zài gěi wǒ yì shuāng kuài zi ma"],
    ["今日は遠慮しておきます。", "今天我就不了，谢谢。", "今天我就不了，謝謝。",
      "I'll pass today, thanks.", "jīn tiān wǒ jiù bù le xiè xie"]
  ]) {
    for (const [language, expected] of [["zh", chinese], ["traditional", traditional], ["en", english]]) {
      const {direct, intent} = resolve(source, language);
      assert.equal(intent, undefined);
      assert.equal(direct.text, expected);
      assert.equal(direct.reading, language === "en" ? null : reading);
      assert.equal(JSON.parse(lessons.explain(source, language, direct.text)).confidence, "matched");
    }
  }
  for (const variant of ["箸もう一膳ください", "お箸をもう 1 膳、お願いします。", "お箸をもう一膳もらえますか?"]) {
    assert.match(resolve(variant).direct.text, /一双筷子/u);
  }
  for (const variant of ["今日は、遠慮しますね", "今日は遠慮させていただきます。", "今回は遠慮しておきます"]) {
    assert.match(resolve(variant).direct.text, /我就不了/u);
  }
  for (const other of ["お箸をもう一本ください", "お箸をもう二膳ください", "お箸を一膳返しました。",
    "今日は遠慮なくいただきます", "今日は遠慮しますか？", "今日は遠慮しておきます？", "撮影はご遠慮ください",
    "今日は遠慮しておきます。明日なら行けます。", "大丈夫ですか？", "それで大丈夫です。", "明日何時に起きればいい？"]) {
    assert.deepEqual(resolve(other), {});
  }
  assert.equal(review("今回は参加を遠慮しておきます。", "这次我就不客气了。").topic, "unsafe");
  assert.equal(resolve("この制服、袖だけ少し短くできますか？").direct.text,
    "这件制服，可以只把袖子改短一点吗？");
  assert.equal(resolve("このシャツの袖だけを少し短くできますか？", "traditional").direct.text,
    "這件襯衫，可以只把袖子改短一點嗎？");
  assert.deepEqual(resolve("この制服、袖だけしか短くできませんか？"), {});
});

test("only Japanese intent options are needed for ambiguous replies", () => {
  for (const source of ["結構です。", "大丈夫です"]) {
    for (const language of ["en", "zh", "traditional"]) {
      const {direct, intent} = resolve(source, language);
      assert.equal(direct, undefined);
      assert.equal(intent.topic, "intent");
      assert.equal(intent.options.length, source.startsWith("大丈夫") ? 3 : 2);
      for (const choice of intent.options) {
        assert.match(choice.label, /[ぁ-ん]/u);
        if (language === "en") assert.equal(choice.reading, null);
        else assert.equal(choice.reading.split(" ").length, choice.text.match(/\p{Script=Han}/gu).length);
      }
    }
  }
  assert.equal(resolve("大丈夫です", "traditional").intent.options[1].text, "這樣就可以了。");
});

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
    assert.deepEqual(resolve(source, "traditional").direct, choice);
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
  assert.equal(read("房卡还了", "fáng kǎ hái le"), "fáng kǎ huán le");
  assert.equal(read("要還給誰", "yào hái gěi shéi"), "yào huán gěi shéi");
  assert.equal(read("还借着", "huán jiè zhe"), "hái jiè zhe");
  assert.equal(read("我也得早起", "wǒ yě de zǎo qǐ"), "wǒ yě děi zǎo qǐ");
  assert.equal(read("現在得跑去才來得及", "xiàn zài dé pǎo qù cái lái dé jí"), "xiàn zài děi pǎo qù cái lái de jí");
  assert.equal(read("講解得太快", "jiǎng jiě dé tài kuài"), "jiǎng jiě de tài kuài");
  assert.equal(read("弹得很好", "tán dé hěn hǎo"), "tán de hěn hǎo");
  assert.equal(read("白天比去年长", "bái tiān bǐ qù nián zhǎng"), "bái tiān bǐ qù nián cháng");
  assert.equal(read("获得奖品", "huò dé jiǎng pǐn"), "huò dé jiǎng pǐn");
  assert.equal(read("校长", "xiào zhǎng"), "xiào zhǎng");
  assert.equal(review("一人分だけ辛くしないでください。", "请只把一人份做成不辣的。").topic, null);
  assert.ok(review("一人分だけ辛くしないでください。", "请把每人份都做成不辣的。").topic);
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
