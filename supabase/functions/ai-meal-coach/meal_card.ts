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

// Kept short on purpose: the free models allow about 8,000 tokens a minute,
// prompt and answer together.
export const MEAL_CARD_RULES = `
MEAL CARD
When the user names or shows food they ate, are eating or are about to eat ("2 roti and dal kitna hoga", "I just
had a samosa", "what do I log for this", "make it 3 rotis"), start the reply with this block, then a blank line,
then your answer. Not for food you suggest, a meal already logged, or a general question about food.
\`\`\`meal
{"is_food": true, "title": "roti with dal", "items": [{"name": "roti", "count": 2, "unit": "piece", "grams": 70, "kcal": 200, "protein_g": 6, "carbs_g": 40, "fat_g": 2, "fiber_g": 5, "confidence": 0.9}, {"name": "dal tadka", "count": null, "unit": "g", "grams": 150, "kcal": 160, "protein_g": 8, "carbs_g": 20, "fat_g": 5, "fiber_g": 4, "confidence": 0.7}]}
\`\`\`
- name: common Indian name, lowercase, 2 to 4 words, with the brand if given. At most 8 items.
- "piece" with a count for foods eaten by the piece; else count null and "g", or "ml" for drinks. grams is the
  whole amount. No amount given: one normal serving, and say which.
- Fill every number with your best estimate, also for foods not in the data. Only count may be null.
The app reprices each food from its own table, so your totals would be wrong: no digits for this meal's calories,
macros or what is left. Write the marks
{{kcal}} {{protein}} {{carbs}} {{fat}} and the app fills them in; for today after it, "{{kcal_left}} kcal left" and
"{{protein_left}} g protein left". Example: "About **{{kcal}} kcal** and **{{protein}} g protein**. You'd still have
{{kcal_left}} kcal left for dinner, so keep the rice small."
Then one to three short sentences on what they asked. Do not list the foods or say it is logged: a card under your
answer shows them with a log button.
`;

// Mirrors asksForIdeas in the app (lib/services/kyno_reply.dart).
const WANTS_IDEAS =
  /\b(?:what|which)\b[^?.!]*\b(?:should|can|could|shall|to|do)\b[^?.!]*\b(?:eat|have|cook|order|make)\b|\b(?:suggest|suggestions?|ideas?|recommend|recipes?)\b/i;

const ABOUT_FOOD =
  /\b(?:calories?|kcals?|cals?|protein|carbs|fats?|macros?|log|eat|eating|ate|eaten|had|having|drank|drink|food|meal|kitna|kitni|kitne|khaya|khayi|khaaya)\b/i;
const ABOUT_TRAINING =
  /\b(?:bench|squats?|deadlifts?|workouts?|exercises?|sets?|reps?|lifts?|muscles?|steps?|sleep|sore|training|gym|weight|trend|week|month)\b/i;

/** Whether this reply may start with a meal block. The app build must show
 *  the card. A request for ideas never gets one (asking the model to tell the
 *  two apart was not reliable, so it never sees the rules), and a training
 *  question does not pay for them. */
export function wantsMealCard(body: unknown): boolean {
  if (!body || typeof body !== 'object') return false;
  const b = body as Record<string, unknown>;
  if (b.log_card !== true) return false;
  const hasPhoto = (Array.isArray(b.images_base64) && b.images_base64.length > 0) || !!b.image_base64;
  const text = typeof b.message === 'string' ? b.message : '';
  if (hasPhoto || /\blog\b/i.test(text)) return true;
  return !WANTS_IDEAS.test(text) && (ABOUT_FOOD.test(text) || !ABOUT_TRAINING.test(text));
}
