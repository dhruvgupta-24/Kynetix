// deno test --allow-all supabase/functions/ai-meal-coach/meal_card_test.ts
import { MEAL_CARD_RULES, wantsMealCard } from './meal_card.ts';
import { normalizeMealPhotoOutput } from '../shared/meal_photo_prompt.ts';

function assert(ok: unknown, msg: string) {
  if (!ok) throw new Error(msg);
}

Deno.test('only an app that asks for the card gets it', () => {
  assert(wantsMealCard({ log_card: true }), 'asked');
  for (const b of [{}, { log_card: 'true' }, { log_card: 1 }, null, 'x']) assert(!wantsMealCard(b), JSON.stringify(b));
});

Deno.test('the example block is a meal the app accepts', () => {
  const m = MEAL_CARD_RULES.match(/```meal\n([\s\S]*?)\n```/);
  assert(m, 'has a block');
  const out = normalizeMealPhotoOutput(m![1]);
  assert(out.items.length === 2 && out.items[0].name === 'roti', 'same contract as meal_photo');
});

Deno.test('the text keeps the house style', () => {
  assert(!/[\u2013\u2014]/.test(MEAL_CARD_RULES), 'no long dashes');
  for (const mark of ['kcal', 'protein', 'carbs', 'fat', 'kcal_left', 'protein_left']) {
    assert(MEAL_CARD_RULES.includes(`{{${mark}}}`), mark);
  }
});
