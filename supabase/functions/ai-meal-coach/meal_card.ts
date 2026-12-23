// The one-tap log card: how Kyno hands a meal to the app.
//
// When the message is about food the person is eating, Kyno starts its reply
// with a ```meal block (the same item contract as meal_photo). The app takes
// the block out of the text, runs the foods through its own food table and
// the person's saved numbers, shows them with a "Log to Lunch" button, and
// writes ITS totals into the sentence wherever Kyno put a mark. So the
// answer, the card and the diary always agree.
//
// Only sent to apps that can read it (body.log_card === true): an older app
// would show the block as text.
//
// Style: no em or en dashes anywhere in this text (the model copies them).

export const MEAL_CARD_RULES = `
=====================================================
MEAL CARD (one tap to log)
=====================================================
WHEN: the message is about food or drink the user is eating, holding, about to eat or just had, and wants its
numbers, whether it fits, or to log it. Examples: a photo of food with or without words, "how many calories in
this", "what should I log for this", "2 roti and dal kitna hoga", "I just had a samosa", "is this ok to eat now",
"make it 3 rotis" (about a meal you just answered).
NOT WHEN: they ask what to eat, for ideas or a recipe, about a menu, about past days or a meal already logged, or
a general question ("is paneer good for a cut").

HOW: start the reply with this block, before any other word, then a blank line, then your answer.
\`\`\`meal
{"is_food": true, "title": "roti with dal", "items": [{"name": "roti", "count": 2, "unit": "piece", "grams": 70, "kcal": 200, "protein_g": 6, "carbs_g": 40, "fat_g": 2, "fiber_g": 5, "confidence": 0.9}, {"name": "dal tadka", "count": null, "unit": "g", "grams": 150, "kcal": 160, "protein_g": 8, "carbs_g": 20, "fat_g": 5, "fiber_g": 4, "confidence": 0.7}]}
\`\`\`
- name: the common Indian name in plain lowercase English letters, 2 to 4 words. Keep a brand if the user or the
  pack gives one. Separate foods are separate items; what is mixed into one dish is one item. At most 8 items.
- count and unit: "piece" with the count for foods eaten by the piece (roti, egg, idli, banana, samosa, slice).
  Otherwise count null and unit "g", or "ml" for drinks. grams is the whole amount eaten (ml for drinks).
- The macros are your estimate for that whole amount, as plain JSON numbers. confidence is 0 to 1.
- If they gave no amount, use one normal serving and say which amount you took.

THE ANSWER: the app prices each food from its own table and the user's saved numbers, so its totals can differ
from yours. Never write this meal's calories or macros yourself. Write these marks and the app fills them in:
{{kcal}} {{protein}} {{carbs}} {{fat}} for this meal, {{kcal_left}} and {{protein_left}} for what is left today
after it. Use the left marks only as "{{kcal_left}} kcal left" and "{{protein_left}} g protein left".
Example: "About **{{kcal}} kcal** and **{{protein}} g protein**. You'd still have {{kcal_left}} kcal left for
dinner, so keep the rice small."
Answer what they asked in one to three short sentences: does it fit, what is good or missing, one thing to change.
Do not list the foods or explain the card: it sits under your answer with a button. Never say it is logged.
`;

/** Whether this app build can show the card. */
export function wantsMealCard(body: unknown): boolean {
  return !!body && typeof body === 'object' && (body as Record<string, unknown>).log_card === true;
}
