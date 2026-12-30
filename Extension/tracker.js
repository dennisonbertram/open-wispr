// Turns Meet's speaking indicator into speaking times. No page access, so it can be tested alone.
(() => {
  // Meet shows speech about this late (measured in a live call on 2026-12-27).
  const START_LAG = 390, STOP_LAG = 290;
  // While someone speaks the indicator changes at least every 0.6 s. A longer silence means the page
  // is frozen or hidden, not that the person is still talking.
  const STALE = 1000;

  class SpeechTracker {
    #open = new Map(); // participant id -> { name, start, seen }
    #done = [];

    /** Whether the turn going on already has a name, so the page need not read it again. */
    hasName(id) {
      return Boolean(this.#open.get(id)?.name);
    }

    speaking(id, name, now) {
      const turn = this.#open.get(id);
      if (turn && now - turn.seen <= STALE) {
        turn.seen = now;
        turn.name = name || turn.name;
        return;
      }
      if (turn) this.#close(id, turn.seen);
      name ||= turn?.name;
      this.#open.set(id, { name, start: now - START_LAG, seen: now });
    }

    silent(id, now) {
      const turn = this.#open.get(id);
      if (turn) this.#close(id, Math.min(now, turn.seen + STALE) - STOP_LAG);
    }

    #close(id, end) {
      const { name, start } = this.#open.get(id);
      this.#open.delete(id);
      if (name && end > start) this.#done.push({ id, name, start, end });
    }

    /** Returns speech since the last call, including the part so far of turns still going on. */
    take(now) {
      for (const [id, turn] of [...this.#open]) {
        if (now - turn.seen > STALE) {
          this.#close(id, turn.seen);
        } else if (turn.name && turn.seen - STOP_LAG > turn.start) {
          const end = turn.seen - STOP_LAG;
          this.#done.push({ id, name: turn.name, start: turn.start, end });
          turn.start = end;
        }
      }
      return this.#done.splice(0);
    }
  }

  globalThis.SpeechTracker = SpeechTracker;
})();
