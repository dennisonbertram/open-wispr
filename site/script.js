/* Open Wispr marketing site — progressive enhancement only. */
(function () {
  "use strict";

  document.documentElement.classList.add("js");

  var reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;

  /* Mobile navigation */
  var nav = document.querySelector(".nav");
  var toggle = document.querySelector(".nav-toggle");

  function closeMenu() {
    if (!nav || !toggle) return;
    nav.classList.remove("menu-open");
    toggle.setAttribute("aria-expanded", "false");
    toggle.setAttribute("aria-label", "Open menu");
  }

  if (nav && toggle) {
    toggle.addEventListener("click", function () {
      var open = nav.classList.toggle("menu-open");
      toggle.setAttribute("aria-expanded", open ? "true" : "false");
      toggle.setAttribute("aria-label", open ? "Close menu" : "Open menu");
    });

    nav.querySelectorAll(".nav-menu a").forEach(function (link) {
      link.addEventListener("click", closeMenu);
    });

    document.addEventListener("keydown", function (event) {
      if (event.key === "Escape" && nav.classList.contains("menu-open")) {
        closeMenu();
        toggle.focus();
      }
    });

    document.addEventListener("click", function (event) {
      if (nav.classList.contains("menu-open") && !nav.contains(event.target)) {
        closeMenu();
      }
    });
  }

  /* Nav depth on scroll */
  function updateNavShadow() {
    if (!nav) return;
    nav.classList.toggle("is-scrolled", window.scrollY > 8);
  }
  updateNavShadow();
  window.addEventListener("scroll", updateNavShadow, { passive: true });

  /* Screenshot fallbacks: hide <img> if the real capture is not present yet. */
  document.querySelectorAll("[data-shot]").forEach(function (frame) {
    var img = frame.querySelector("img");
    if (!img) return;
    function markMissing() {
      frame.classList.add("is-missing");
    }
    function markLoaded() {
      frame.classList.remove("is-missing");
    }
    img.addEventListener("error", markMissing);
    img.addEventListener("load", markLoaded);
    if (img.complete) {
      if (img.naturalWidth === 0) markMissing();
      else markLoaded();
    }
  });

  /* Reveal on scroll (skipped when reduced motion is preferred). */
  var revealEls = Array.prototype.slice.call(document.querySelectorAll(".reveal"));
  if (!revealEls.length) return;

  if (reduceMotion || !("IntersectionObserver" in window)) {
    revealEls.forEach(function (el) {
      el.classList.add("in");
    });
    return;
  }

  var observer = new IntersectionObserver(
    function (entries) {
      entries.forEach(function (entry) {
        if (entry.isIntersecting) {
          entry.target.classList.add("in");
          observer.unobserve(entry.target);
        }
      });
    },
    { rootMargin: "0px 0px -8% 0px", threshold: 0.08 }
  );

  revealEls.forEach(function (el) {
    observer.observe(el);
  });
})();
