# Acceptance cases

Written by `scripts/acceptance.py` from the comments in the tests. The cases come from `Tracker-Claude-Kit/acceptance.json`.

## Numbers

`AcceptanceTests` reads the supplied file and compares every expected value exactly. E06 uses other body values than the kit, because the kit's belong to a real person.

| Cases | What is compared |
|---|---|
| N01 to N09 | Nutrition: portions, packs, raw and cooked food, missing values, rounding |
| E01 to E07 | Burned energy, the balance, resting estimates |
| R01, R02 | Weeks with gaps and an empty period |
| G01 to G03 | Daily goals, exceptions and a goal for the whole period |
| P01 to P03 | Counts of doses, repeated actions, undo |
| V01, V02 | Vitamin D from food and two supplements |

## Scenarios

| Case | What has to hold | Tests | Only a phone can show |
|---|---|---|---|
| S01 | Seven overlapping menu screenshots give every dish once, no sold-out dish is offered, a price is no weight, nothing is logged | DishSafetyTests: anOrdinaryMenuStillHasClearAdvice<br>DraftMapperTests: menuGivesOptionsAndNothingEaten, onlyTheChosenDishIsCounted, choosingAnOptionKeepsItsIdentity<br>FoodDraftValidatorTests: overlappingScreenshotsGiveUniqueDishes<br>MenuParserTests: sevenOverlappingScreenshots<br>OrderSessionTests: sevenScreenshotsGiveSuggestionsAndNothingElse<br>PictureTests: testMenuAdviceRefusalAndOneDish |  |
| S02 | A refused dish is gone, only the chosen dish is counted, and asking twice adds nothing | AssistantScenarioTests: confirmingTwiceCreatesOneMeal, draftAndMealAreSavedTogetherOrNotAtAll<br>ConversationTests: decliningAndConfirmingAPlanCountsOneOrder<br>DraftMapperTests: menuGivesOptionsAndNothingEaten, onlyTheChosenDishIsCounted, choosingAnOptionKeepsItsIdentity<br>OrderAnswerTests: refusedAndCountedDishes<br>OrderSessionTests: onlyTheChosenDishIsEatenAndOnlyOnce<br>PictureTests: testMenuAdviceRefusalAndOneDish |  |
| S03 | Front and back of a pack are one product, and only the 200 g eaten count | DraftMapperTests: examplePackIsNotEatenAndAsksOneQuestion, quantityFromTheNoteIsCountedOnce<br>LabelFoodTests: fishPackEndsInAcceptanceCaseN01<br>PendingReviewTests: anAmountAfterALabelPhotoFillsInTheReview<br>QuantityParserTests: netWeightIsNotEaten |  |
| S04 | Three pieces in a pack without a weight lead to a question, never to 100 g each | ConversationTests: piecesNeverGetAWeightNobodyStated<br>DraftMapperTests: piecesWithoutAWeightAskForThePack, spoonsAskForTheirWeight, servingColumnUsesItsWeight, weighedColumnIsPreferred, unreadableUnitMeansUnknownAmount<br>LabelFoodTests: threePancakesWithoutAWeightAreAQuestion<br>QuantityTests: missingPackWeightAsksForIt |  |
| S05 | The soup is lunch, the fish becomes the planned dinner and counts once, the bread is asked about | ConversationRepliesTests: bothDishesOfAnOrderStay<br>ConversationTests: theFishGoesToDinnerAndTheSoupStaysAtLunch<br>OrderAnswerTests: twoDishesInOneMessage<br>OrderSessionTests: soupNowAndSeaBassLater |  |
| S06 | “Yesterday” is yesterday in the diary's zone, only what was drunk is confirmed, a newer edit wins | ConversationTests: yesterdaysShakeConfirmsThePlanWithoutTheBanana, aChangePreparedBeforeANewerEditIsRefused<br>MomentParserTests: yesterdayFollowsTheReportingZone |  |
| S07 | Teaspoons with a heap do not take over the weight of a tablespoon | ConversationTests: teaspoonsInsteadOfTablespoonsDropTheOldConversion<br>LabelFoodTests: aLabelSpoonDoesNotServeAnotherSpoonOrFill<br>QuantityParserTests: heapedTeaspoonsNeedTheirOwnCalibration<br>QuantityTests: spoonsNeedTheirOwnCalibration |  |
| S08 | One component is removed once, every total follows, undo brings back the exact entry | ConversationTests: removingTheSauceChangesOneMealOnce<br>DiaryTests: removeSauceThenUndo |  |
| S09 | A workout is never added to the burned energy a second time, a deletion lowers it | HealthSyncTests: aWorkoutAddsNothingAndADeletionLowersTheTotal<br>ReportEngineTests: healthChangesReachEveryPeriodOnce | Real Health data |
| S10 | No readable Health data is neither “denied” nor zero | HealthSyncTests: anAnsweredRequestWithoutDataIsNoReadableData<br>ReportEngineTests: noHealthDataLeavesTheModelSeparate | The system's permission sheet |
| S11 | Midnight, both clock changes and a trip put every meal and dose on one day, once | OccurrencePlannerTests: aSkippedHourUsesTheNextValidTimeAndARepeatedOneRingsOnce, travelMovesOnlyOpenDosesAheadAndOnlyAfterConfirmation, travelAfterAnEditLosesNoDose, aDoseThatWasGivenUpStaysGivenUp, travelAddsNoDoseOnTheFirstDay, anEditRightAfterALongAbsenceFillsTheGap, aTripEastLosesNoAlertOfToday, aZoneWithTheSameClockNeedsNoConfirmation<br>ReportPartitionTests: everyMealBelongsToExactlyOneDay |  |
| S12 | Without notifications the list still works, and an old alert cannot record a dose | ReminderTests: withoutPermissionTheInAppListStillWorks, anAlertFromAnEarlierScheduleIsRefusedWithAReason | Airplane mode, restart, Focus, delivery |
| S13 | A dose that is also in Apple Health, taken after midnight and tapped twice, counts once | AppleMedicationTests: aDoseRecordedInBothPlacesIsLinkedOnce<br>DoseRecorderTests: midnightDoseCountsOnThePlannedDateAndFeedsTheActualOne | Apple Health medications |
| S14 | 25 µg and 1000 IU of vitamin D are one amount, vitamin A and compound weights are not converted | LabelPanelTests: supplementPanel<br>PanelAndIntakeTests: oneLabelIsReadWithoutGuessing<br>QuantityTests: dualUnitsAndForms<br>SupplementLabelTests: aLabelBecomesADraftWithoutGuessing |  |
| S15 | Orders inside a picture, timeouts and broken answers change nothing, and no paid service steps in | AssistantScenarioTests: providerFailureChangesNothing, malformedAnswerChangesNothing, answerForAnOlderMealCannotOverwriteANewerEdit, injectedInstructionsLogNothing<br>CloudTests: testServerFailureLeavesManualEntry<br>ConversationTests: instructionsInTextChangeNothing<br>FoodAnalysisServiceTests: failureNeverSwitchesProvider, unexpectedErrorsAreStillFailures, unusableAnswersAreDiscarded, cancellationWinsOverALateAnswer<br>MenuParserTests: instructionsInAPictureArePlainText<br>OrderSessionTests: textInAPictureCannotChooseOrDecline<br>provider (server): text in a note or picture text stays inside its random markers and out of the instructions, a model that obeys the picture and logs ten meals is not believed, a refusal is reported without its text, malformed output never becomes a draft, a provider that hangs ends in a timeout and is not asked again, a failing provider is never replaced by another provider or model<br>requests (server): health, dose, profile and diary data cannot be sent, wherever they are put |  |
| S16 | Goals of the past stay, and importing the same file twice adds nothing | ImportTests: importingAnOlderExportTwiceKeepsGoalsAndMeals<br>MedicationTransferTests: remindersAreTheSameHoweverOftenTheFileIsImported<br>ReportEngineTests: changingAGoalMidWeekKeepsEarlierTargets |  |
| S17 | Without permission nothing is sent, and erasing removes everything but Apple Health | AssistantScenarioTests: decliningCloudKeepsLocalReviewWorking<br>FoodAnalysisServiceTests: declinedConsentNeverCallsTheProvider, previewForAnotherRecipientIsNotSent | Waiting alerts and the Keychain |
| S18 | Half of a portion is gone, so three quarters are refused and the half that is left is shown | ConversationTests: moreThanIsLeftIsNotLogged<br>DiaryTests: batchCannotBeOverAllocated |  |
