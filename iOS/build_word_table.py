"""Makes Keyboard/words.txt, the word table behind the keyboard's suggestions.

python3 build_word_table.py eng_sentences.tsv.bz2   (from tatoeba.org/downloads, CC BY 2.0)

First block: words, the most common first. Then a blank line. Then one line for each context
(the last word, the last two, or ^ for the start of a sentence), a tab, and the likely next words.
"""
import bz2, collections, re, sys

BLOCKED = re.compile(r"^(fuck|shit|bitch|cunt|dick|cock|pussy|whore|slut|bastard|asshole|nigg|fag|rape|kill|suicid|sex|porn|naked)")
word = re.compile(r"[A-Za-z]+(?:'[a-z]+)*")
sentences = []
for line in bz2.open(sys.argv[1], "rt", encoding="utf8"):
    parts = line.rstrip("\n").split("\t")
    if len(parts) == 3 and parts[2].isascii():
        sentences += [re.sub(r"[,;:]", " ", s) for s in re.split(r"(?<=[.?!])\s+", parts[2])]

# A word is written the way it is usually written inside a sentence.
form = collections.defaultdict(collections.Counter)
for s in sentences:
    for w in word.findall(s)[1:]:
        form[w.lower()][w] += 1
known = {k: c.most_common(1)[0][0] for k, c in form.items()}
count = collections.Counter({k: sum(c.values()) for k, c in form.items()})
common = [k for k, n in count.most_common() if n >= 4 and (len(k) > 1 or k in "ai") and not BLOCKED.match(k)]
allowed = set(common)
days = set("monday tuesday wednesday thursday friday saturday sunday january february march april may june july august september october november december christmas english".split())
# The collection is full of the same made-up people, so names are never predicted.
def predicted(k): return k in allowed and (known[k][0].islower() or known[k].startswith("I'") or known[k] == "I" or k in days)

after = collections.defaultdict(collections.Counter)
for s in sentences:
    ws = [w.lower() for w in word.findall(s)]
    if len(ws) < 2: continue
    for i, w in enumerate(ws):
        if not predicted(w): continue
        if i == 0: after["^"][w] += 1; continue
        after[ws[i - 1]][w] += 1
        after[("^ " if i == 1 else ws[i - 2] + " ") + ws[i - 1]][w] += 1

lines = []
for context, following in after.items():
    pair = " " in context
    if sum(following.values()) < (25 if pair else 3) or any(p != "^" and not predicted(p) for p in context.split()): continue
    best = [known[w] for w, n in following.most_common(6 if pair else 12) if n >= 2]
    if best: lines.append(context + "\t" + " ".join(best))
with open("Keyboard/words.txt", "w") as out:
    out.write("\n".join(known[k] for k in common[:30000]) + "\n\n" + "\n".join(sorted(lines)) + "\n")
print(len(sentences), "sentences,", min(len(common), 30000), "words,", len(lines), "contexts")
