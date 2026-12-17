# Horses of Hoofprint Bay - enum reference (game build Unity 6000.4.5f1, IL2CPP metadata v39)

Source: member names read in declaration order from the game's global-metadata.dat string table
(Il2CppInspectorRedux was blocked by Windows Application Control on the author's test PC; official Il2CppDumper
cannot read metadata v39). Numeric values assume members are numbered in declaration order from 0
unless noted. Each list was cross-checked against the value ranges in a real Ranch save.json.

## Horse file (Saves~\Horses\<uuid>.json = { horseData{}, offspring[] } + <uuid>.png portrait)

| JSON field | Meaning | Values |
|---|---|---|
| gender | HorseGender | 0 MARE, 1 STALLION, 2 GELDING (verified vs names) |
| whereabouts | WhereaboutsType | -1 NEVER_OWNED, 0 AT_YARD, 1 BOARDED_WITHOUT_TRAINING, 2 BOARDED_WITH_TRAINING, 3 SOLD, 4 EXPORTED, 5 XX_REMOVED_OVERCROWDED, 6 DIED_OLD_AGE, 7 DIED_MEDICAL, 8 LIVERY |
| personalities[].type | Personality | 0 EASY_KEEPER, 1 HARD_KEEPER, 2 SNACKY, 3 CUDDLY, 4 NEAT_FREAK, 5 MUD_LOVER, 6 SURE_FOOTED, 7 INJURY_PRONE, 8 GOOD_MOM, 9 GOOD_INHERITER, 10 BAD_INHERITER, 11 REBELLIOUS, 12 ENERGETIC, 13 CHILL |
| medicalConditions[].type | MedicalCondition | 0 ABRASION, 1 INFECTED_ABRASION, 2 CUT, 3 INFECTED_CUT, 4 SEPSIS, 5 LAME, 6 THIRSTY, 7 DEHYDRATED, 8 HUNGRY, 9 MALNOURISHED, 10 THRUSH, 11 SADDLE_SORES, 12 HOOF_ABSCESS, 13 EXHAUSTED, 14 TENDON_INJURY, 15 EXPLOSIVE, 16 OVERWEIGHT, 17 LAMINITIS, 18 DEATH |
| tack[0..8] (index = slot) | TackType | 0 BRIDLE, 1 SADDLE, 2 SADDLE_PAD, 3 HALF_PAD, 4 BREAST_COLLAR, 5 BOOTS_FRONT, 6 BOOTS_HIND, 7 EAR_BONNET, 8 RUG (9 slots, matches array length) |
| hoofDirts / bodyDirts / bodyRoughFurs / maneAndTailDirts | DirtType | HOOF, BODY_DIRT, BODY_ROUGH_FUR, MANE_AND_TAIL (one bool array each, 10/32/32/9 entries) |
| stableGroup | index of stable group | -1 none, 0..4 (5 stable groups) |
| experiencePerDiscipline[0..3] | Discipline | slot 0 UNNAMED (values 0-1 only in the sample data), then CAPRILLI, SHOWJUMPING, CROSSCOUNTRY in some order - NOT VERIFIED which slot is which; the enum shows only 3 names for 4 slots. Treat as numbers. |
| itchySpot | not an enum | integer 0..6 (7 spots), no names in metadata |
| activitiesToday[] | ints 0..7 | enum not resolved; leave read-only |

Other enums seen (not used by horse files): BuildingType, Gait (BACK_UP STAND WALK TROT CANTER), RidingLevel
(FIRST_TRAINING COMPETITION_READY PLACED_1..4 WON_1..4), RideableStatus (TOO_YOUNG TOO_OLD TOO_EXPLOSIVE TOO_ILL
PREGNANT HAS_FOAL DONE_FOR_TODAY UNRIDABLE_LIVERY), LiveryType (PART FULL SCHOOLING), ActivityType
(EXERCISE COMPETITION BREED TRADE_SEMEN LESSON - count does not reach the 0..7 seen, so not the type of activitiesToday).

## Facts about the sample files
- All 43 files in Saves~\Horses have whereabouts 4 = EXPORTED: that folder is the game's export folder.
- friedhof\*.json (8 files) are zero-filled (NUL bytes) since 11-15 02:57; PNGs are intact.
- Ranch save has validation.txt (hash); horse files have none. Never edit Games\.

## Update (v0.2)
- Discipline slots: 0 Training(NONE), 1 Caprilli, 2 Showjumping, 3 Cross Country (order of the game's Discipline.* localization keys).
- activitiesToday: 0 Feed, 1 Brush, 2 Exercise, 3 Competition, 4 Breed, 5 Trade semen, 6 Training, 7 Lesson.
- Personality and medical descriptions in Hufschmied are the game's own English texts (resources.assets, keys Personality.description.* / MedicalCondition.description.*).
- Status and gender text are plain-language descriptions written from the enum names (not game text).
- Still unknown: itchySpot names (int 0..6), stableGroup meaning, age unit, stat limits.

## Save checksum (validation.txt)
validation.txt = lowercase hex (64 chars, no trailing newline) of HMAC-SHA256 over the RAW bytes of save*.json,
key (ASCII) = "someVeryTastyPepper" (a string literal in the game's metadata). Matches 79 of 82 saves in the sample folder
(mismatches: 2/save6.json, 2/save8.json, Ranch/save206.json - changed outside the game or caught mid-save).
Hufschmied rewrites validation.txt on every save. Not yet verified by loading an edited save inside the game.
