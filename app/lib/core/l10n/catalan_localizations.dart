// Los nombres de los métodos son las claves del ARB.
// ignore_for_file: non_constant_identifier_names

import '../../l10n/app_localizations_ca.dart';
import 'catalan_elision.dart';

/// Los textos en catalán con «de» apostrofado delante del nombre que lo pide
/// («Mòbil d'Aritz»). El ARB no puede decidirlo, porque el nombre se conoce al
/// pintar: aquí se rehace cada texto que lleva «de {nombre}».
///
/// `test/core/catalan_localizations_test.dart` recorre `app_ca.arb` y falla si
/// falta alguno: un texto nuevo con «de {name}», `{person}`, `{giver}`,
/// `{current}` o `{item}` se añade aquí.
class CatalanLocalizations extends AppLocalizationsCa {
  @override
  String statusCheckboxLabel(String item, String status) =>
      elideDe(super.statusCheckboxLabel(item, status), [item]);

  @override
  String occasionBirthdayOf(String name) =>
      elideDe(super.occasionBirthdayOf(name), [name]);

  @override
  String lockBiometricHintNamed(String name) =>
      elideDe(super.lockBiometricHintNamed(name), [name]);

  @override
  String giftStatusPickerTitle(String item) =>
      elideDe(super.giftStatusPickerTitle(item), [item]);

  @override
  String giftAddedNotice(String name) =>
      elideDe(super.giftAddedNotice(name), [name]);

  @override
  String giftDuplicateBody(String title, String person, String giver) =>
      elideDe(super.giftDuplicateBody(title, person, giver), [person]);

  @override
  String budgetEditFor(String name) =>
      elideDe(super.budgetEditFor(name), [name]);

  @override
  String budgetSheetTitle(String name) =>
      elideDe(super.budgetSheetTitle(name), [name]);

  @override
  String joinDoneBody(String name) => elideDe(super.joinDoneBody(name), [name]);

  @override
  String joinInviteDoneBody(String name) =>
      elideDe(super.joinInviteDoneBody(name), [name]);

  @override
  String repartoSheetNobodyYet(String giver, String person) =>
      elideDe(super.repartoSheetNobodyYet(giver, person), [giver]);

  @override
  String repartoSheetNewGiftFrom(String giver) =>
      elideDe(super.repartoSheetNewGiftFrom(giver), [giver]);

  @override
  String repartoSheetOpenList(String person) =>
      elideDe(super.repartoSheetOpenList(person), [person]);

  @override
  String repartoSheetLabel(String giver, String person) =>
      elideDe(super.repartoSheetLabel(giver, person), [giver]);

  @override
  String repartoPersonSheetLabel(String person) =>
      elideDe(super.repartoPersonSheetLabel(person), [person]);

  @override
  String repartoPersonOpen(String person) =>
      elideDe(super.repartoPersonOpen(person), [person]);

  @override
  String pairingV2ClaimTitle(String name) =>
      elideDe(super.pairingV2ClaimTitle(name), [name]);

  @override
  String pairingV2ClaimYes(String name) =>
      elideDe(super.pairingV2ClaimYes(name), [name]);

  @override
  String deviceApproveQuestion(String name) =>
      elideDe(super.deviceApproveQuestion(name), [name]);

  @override
  String deviceApproveYes(String name) =>
      elideDe(super.deviceApproveYes(name), [name]);

  @override
  String webGateChoosePinTitle(String name) =>
      elideDe(super.webGateChoosePinTitle(name), [name]);

  @override
  String devicesWebOf(String name) => elideDe(super.devicesWebOf(name), [name]);

  @override
  String selfChangeConfirmIntro(String name) =>
      elideDe(super.selfChangeConfirmIntro(name), [name]);

  @override
  String selfChangePendingBody(String name) =>
      elideDe(super.selfChangePendingBody(name), [name]);

  @override
  String healthPausedBody(String current, String requested) =>
      elideDe(super.healthPausedBody(current, requested), [current]);

  @override
  String protectionEffectKept(String name) =>
      elideDe(super.protectionEffectKept(name), [name]);

  @override
  String protectionWaitingBody(String name) =>
      elideDe(super.protectionWaitingBody(name), [name]);

  @override
  String protectionConfirmBody(String name) =>
      elideDe(super.protectionConfirmBody(name), [name]);

  @override
  String protectionCannotDeactivate(String name) =>
      elideDe(super.protectionCannotDeactivate(name), [name]);

  @override
  String protectionNeedConfirmer(String name) =>
      elideDe(super.protectionNeedConfirmer(name), [name]);

  @override
  String protectionNeedConfirmerOwn(String name) =>
      elideDe(super.protectionNeedConfirmerOwn(name), [name]);

  @override
  String protectionRequesterPending(String name) =>
      elideDe(super.protectionRequesterPending(name), [name]);

  @override
  String protectionRequesterRevoked(String name) =>
      elideDe(super.protectionRequesterRevoked(name), [name]);

  @override
  String protectionRequesterAmbiguous(String name) =>
      elideDe(super.protectionRequesterAmbiguous(name), [name]);

  @override
  String protectionReason_protectedPerson(String name) =>
      elideDe(super.protectionReason_protectedPerson(name), [name]);

  @override
  String protectionReason_ownRequestsRestricted(String name) =>
      elideDe(super.protectionReason_ownRequestsRestricted(name), [name]);

  @override
  String protectionReason_missingEpochKey(String name) =>
      elideDe(super.protectionReason_missingEpochKey(name), [name]);

  @override
  String protectionReason_protectionPending(String name) =>
      elideDe(super.protectionReason_protectionPending(name), [name]);

  @override
  String protectionReason_unreadableSlot(String name) =>
      elideDe(super.protectionReason_unreadableSlot(name), [name]);

  @override
  String boardRowMore(String name) => elideDe(super.boardRowMore(name), [name]);

  @override
  String recoverDoneSelf(String name) =>
      elideDe(super.recoverDoneSelf(name), [name]);

  @override
  String devicePersonBlockedThisTitle(String name) =>
      elideDe(super.devicePersonBlockedThisTitle(name), [name]);

  @override
  String giverLinkedNameHint(String name) =>
      elideDe(super.giverLinkedNameHint(name), [name]);

  @override
  String giverLinkConfirmBody(String giver, String name) =>
      elideDe(super.giverLinkConfirmBody(giver, name), [name]);

  @override
  String giverUnlinkConfirmTitle(String name) =>
      elideDe(super.giverUnlinkConfirmTitle(name), [name]);

  @override
  String giverUnlinkConfirmBody(String name) =>
      elideDe(super.giverUnlinkConfirmBody(name), [name]);

  @override
  String pairingV2HostCompareFor(String name) =>
      elideDe(super.pairingV2HostCompareFor(name), [name]);

  @override
  String protectionReason_webUseMobile(String name) =>
      elideDe(super.protectionReason_webUseMobile(name), [name]);

  @override
  String devicePersonBlockedThisTitleWeb(String name) =>
      elideDe(super.devicePersonBlockedThisTitleWeb(name), [name]);

  @override
  String wishPlanNote(String name) => elideDe(super.wishPlanNote(name), [name]);

  @override
  String wishProblemBlock(String name) =>
      elideDe(super.wishProblemBlock(name), [name]);

  @override
  String wishProblemBlockFull(String name) =>
      elideDe(super.wishProblemBlockFull(name), [name]);

  @override
  String devicesPhoneOf(String name) =>
      elideDe(super.devicesPhoneOf(name), [name]);
}
