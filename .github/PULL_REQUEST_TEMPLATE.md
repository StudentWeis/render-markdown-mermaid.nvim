<!--
PR title follows the commit rules in .agents/skills/contribution-flow/SKILL.md:
imperative observable outcome, no Conventional Commits type: prefix, ~70 chars max.
Example: Fall back to source when diagram exceeds window width
-->

## Summary

<!-- Explain why this change is needed and its observable outcome. -->

## Linked Issue

<!-- Replace with Closes #<number>, or remove if no Issue applies. -->

Closes #

## Verification

<!-- Commands run and key scenarios verified. -->

- [ ] Required local gate passes (`npm run check`)
- [ ] Prebuilt `dist/render.mjs` and `dist/THIRD_PARTY_LICENSES.txt` updated when bridge inputs change

## Checklist

- [ ] PR title describes the observable outcome and follows repository commit rules
- [ ] Branch is rebased onto latest `origin/main` and intermediate commits are squashed into clean, atomic commit(s) before merge
- [ ] No unrelated changes mixed in
