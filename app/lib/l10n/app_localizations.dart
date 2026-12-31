import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_ca.dart';
import 'app_localizations_en.dart';
import 'app_localizations_es.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('ca'),
    Locale('en'),
    Locale('es'),
  ];

  /// Nombre comercial de la app (no se traduce).
  ///
  /// In es, this message translates to:
  /// **'Gift Huddle'**
  String get appTitle;

  /// Etiqueta accesible de la barra inferior.
  ///
  /// In es, this message translates to:
  /// **'Navegación principal'**
  String get navMainLabel;

  /// Destino de la barra inferior: la lista de regalos de cada persona a la que se regala (pareja, hermanos, sobrinos, niños...).
  ///
  /// In es, this message translates to:
  /// **'Personas'**
  String get navPeople;

  /// Destino de la barra inferior y título de su pantalla: la rejilla de quién regala qué a cada persona (Reparto).
  ///
  /// In es, this message translates to:
  /// **'Reparto'**
  String get navFamily;

  /// Etiqueta corta de Reparto en la barra inferior; tiene que caber en una línea (el título de la pantalla es navFamily).
  ///
  /// In es, this message translates to:
  /// **'Reparto'**
  String get navFamilyShort;

  /// Destino de la barra inferior: Navidad, Reyes, cumpleaños y otras fechas.
  ///
  /// In es, this message translates to:
  /// **'Ocasiones'**
  String get navOccasions;

  /// Destino de la barra inferior y título de la pantalla de ajustes.
  ///
  /// In es, this message translates to:
  /// **'Ajustes'**
  String get navSettings;

  /// Título del estado vacío de la pantalla Personas.
  ///
  /// In es, this message translates to:
  /// **'Aún no hay personas'**
  String get emptyPeopleTitle;

  /// Explicación del estado vacío de la pantalla Personas.
  ///
  /// In es, this message translates to:
  /// **'Añade a las personas a las que regaláis para empezar sus listas de regalos.'**
  String get emptyPeopleMessage;

  /// Título del estado vacío de la pantalla Familia.
  ///
  /// In es, this message translates to:
  /// **'Faltan personas'**
  String get emptyFamilyTitle;

  /// Explicación del estado vacío de la pantalla Familia.
  ///
  /// In es, this message translates to:
  /// **'Para ver el reparto, hace falta al menos una persona que regale y una que reciba.'**
  String get emptyFamilyMessage;

  /// Título del estado vacío de la pantalla Ocasiones.
  ///
  /// In es, this message translates to:
  /// **'Sin ocasiones'**
  String get emptyOccasionsTitle;

  /// Explicación del estado vacío de la pantalla Ocasiones.
  ///
  /// In es, this message translates to:
  /// **'Navidad, cumpleaños y otras fechas aparecerán aquí con su cuenta atrás.'**
  String get emptyOccasionsMessage;

  /// Etiqueta accesible del botón de volver; {title} es el nombre de la pantalla anterior.
  ///
  /// In es, this message translates to:
  /// **'Volver a {title}'**
  String backTo(String title);

  /// Entrada de Ajustes y título de su pantalla: color, tema claro u oscuro y temas de ocasión.
  ///
  /// In es, this message translates to:
  /// **'Apariencia'**
  String get settingsAppearance;

  /// Fila de Ajustes para elegir el idioma de la app.
  ///
  /// In es, this message translates to:
  /// **'Idioma'**
  String get settingsLanguage;

  /// Opción de idioma que sigue al del móvil.
  ///
  /// In es, this message translates to:
  /// **'Sistema'**
  String get settingsLanguageSystem;

  /// Nombre del español en su propia lengua; igual en los tres idiomas.
  ///
  /// In es, this message translates to:
  /// **'Español'**
  String get settingsLanguageSpanish;

  /// Nombre del catalán en su propia lengua; igual en los tres idiomas.
  ///
  /// In es, this message translates to:
  /// **'Català'**
  String get settingsLanguageCatalan;

  /// Nombre del inglés en su propia lengua; igual en los tres idiomas.
  ///
  /// In es, this message translates to:
  /// **'English'**
  String get settingsLanguageEnglish;

  /// Cabecera de la sección donde se elige el color de la app.
  ///
  /// In es, this message translates to:
  /// **'Color'**
  String get appearanceColorSection;

  /// Etiqueta accesible del grupo de ocho muestras de color.
  ///
  /// In es, this message translates to:
  /// **'Color de la app'**
  String get appearanceColorGroup;

  /// Cabecera de la sección claro/oscuro.
  ///
  /// In es, this message translates to:
  /// **'Tema'**
  String get appearanceThemeSection;

  /// Etiqueta accesible del selector Sistema / Claro / Oscuro.
  ///
  /// In es, this message translates to:
  /// **'Tema claro u oscuro'**
  String get appearanceThemeGroup;

  /// Opción de tema: sigue el del teléfono.
  ///
  /// In es, this message translates to:
  /// **'Sistema'**
  String get themeSystem;

  /// Opción de tema claro.
  ///
  /// In es, this message translates to:
  /// **'Claro'**
  String get themeLight;

  /// Opción de tema oscuro.
  ///
  /// In es, this message translates to:
  /// **'Oscuro'**
  String get themeDark;

  /// Interruptor que activa los temas de ocasión.
  ///
  /// In es, this message translates to:
  /// **'Temas de ocasión (Navidad, cumpleaños)'**
  String get appearanceOccasionTitle;

  /// Explicación bajo el interruptor de temas de ocasión.
  ///
  /// In es, this message translates to:
  /// **'El color y la cabecera de la lista cambian según la ocasión.'**
  String get appearanceOccasionHint;

  /// Interruptor que activa las vibraciones suaves al tocar.
  ///
  /// In es, this message translates to:
  /// **'Vibraciones'**
  String get appearanceHapticsTitle;

  /// Explicación bajo el interruptor de vibraciones.
  ///
  /// In es, this message translates to:
  /// **'Desactiva esta opción para apagar todas las vibraciones de la app, incluidas las que notas al marcar una casilla, eliminar un regalo o introducir un PIN incorrecto.'**
  String get appearanceHapticsHint;

  /// Cabecera de la muestra con una fila de regalo y una cuenta atrás.
  ///
  /// In es, this message translates to:
  /// **'Vista previa'**
  String get appearancePreview;

  /// Nombre del color lavanda (el de serie).
  ///
  /// In es, this message translates to:
  /// **'Lavanda'**
  String get accentLavender;

  /// Nombre del color salvia.
  ///
  /// In es, this message translates to:
  /// **'Salvia'**
  String get accentSage;

  /// Nombre del color melocotón.
  ///
  /// In es, this message translates to:
  /// **'Melocotón'**
  String get accentPeach;

  /// Nombre del color cielo.
  ///
  /// In es, this message translates to:
  /// **'Cielo'**
  String get accentSky;

  /// Nombre del color rosa.
  ///
  /// In es, this message translates to:
  /// **'Rosa'**
  String get accentRose;

  /// Nombre del color mantequilla.
  ///
  /// In es, this message translates to:
  /// **'Mantequilla'**
  String get accentButter;

  /// Estado de un regalo: solo es una idea.
  ///
  /// In es, this message translates to:
  /// **'Idea'**
  String get statusIdea;

  /// Estado de un regalo: ya se sabe cuál es, falta comprarlo.
  ///
  /// In es, this message translates to:
  /// **'Decidido'**
  String get statusDecided;

  /// Estado de un regalo: comprado, aún no ha llegado.
  ///
  /// In es, this message translates to:
  /// **'Comprado'**
  String get statusBought;

  /// Estado de un regalo: el pedido ya está en casa.
  ///
  /// In es, this message translates to:
  /// **'Llegó'**
  String get statusArrived;

  /// Estado de un regalo: envuelto y listo.
  ///
  /// In es, this message translates to:
  /// **'Envuelto'**
  String get statusWrapped;

  /// Estado de un regalo: ya se ha entregado.
  ///
  /// In es, this message translates to:
  /// **'Entregado'**
  String get statusDelivered;

  /// Etiqueta accesible de la casilla de estado cuando se puede tocar para cambiarlo.
  ///
  /// In es, this message translates to:
  /// **'Cambiar estado de {item}. Estado actual: {status}'**
  String statusCheckboxLabel(String item, String status);

  /// Etiqueta accesible de un estado que solo se muestra.
  ///
  /// In es, this message translates to:
  /// **'Estado: {status}'**
  String statusReadOnlyLabel(String status);

  /// Quien regala todavía no está decidido.
  ///
  /// In es, this message translates to:
  /// **'Sin asignar'**
  String get giverUnassigned;

  /// Texto junto al número de la tarjeta de cuenta atrás. {name} lleva su artículo si hace falta (Reyes, el cumpleaños).
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{día para {name}} other{días para {name}}}'**
  String countdownDaysFor(int count, String name);

  /// Fecha de hoy bajo la cuenta atrás.
  ///
  /// In es, this message translates to:
  /// **'Hoy es {date}'**
  String todayIs(DateTime date);

  /// Regalo de ejemplo de la vista previa de Apariencia.
  ///
  /// In es, this message translates to:
  /// **'Estación de bomberos de bloques'**
  String get previewGiftName;

  /// Quien regala en la vista previa: la propia casa.
  ///
  /// In es, this message translates to:
  /// **'Nosotros'**
  String get previewGiver;

  /// Ocasión de ejemplo de la cuenta atrás de la vista previa.
  ///
  /// In es, this message translates to:
  /// **'Reyes'**
  String get previewOccasion;

  /// Texto que acompaña al fichero .gifthuddle al compartirlo por WhatsApp, correo u otra app.
  ///
  /// In es, this message translates to:
  /// **'Abre el fichero con Gift Huddle para ver los cambios en la lista.'**
  String get shareEnvelopeText;

  /// Nombre de la ocasión del Tió de Nadal, guardada al crear las ocasiones de serie.
  ///
  /// In es, this message translates to:
  /// **'Tió'**
  String get occasionNameTio;

  /// Nombre de la ocasión de Navidad (25 de diciembre), guardada al crear las ocasiones de serie.
  ///
  /// In es, this message translates to:
  /// **'Navidad'**
  String get occasionNameSanta;

  /// Nombre de la ocasión de los Reyes Magos (6 de enero), guardada al crear las ocasiones de serie.
  ///
  /// In es, this message translates to:
  /// **'Reyes'**
  String get occasionNameKings;

  /// Nombre de la ocasión de cumpleaños de una persona.
  ///
  /// In es, this message translates to:
  /// **'Cumpleaños de {name}'**
  String occasionBirthdayOf(String name);

  /// Error al importar: los datos no son un sobre válido.
  ///
  /// In es, this message translates to:
  /// **'Este fichero o texto no es un envío de Gift Huddle.'**
  String get shareErrorNotEnvelope;

  /// Error al importar: el sobre es de otra lista.
  ///
  /// In es, this message translates to:
  /// **'Este envío es de otro grupo. Conecta los móviles con el código QR.'**
  String get shareErrorWrongList;

  /// Error al importar: la clave no vale o el sobre está manipulado.
  ///
  /// In es, this message translates to:
  /// **'No se puede abrir este envío. Puede estar dañado o ser de otro grupo.'**
  String get shareErrorAuth;

  /// Error al importar: el sobre supera el tamaño máximo.
  ///
  /// In es, this message translates to:
  /// **'Este envío es demasiado grande.'**
  String get shareErrorTooLarge;

  /// Error al importar: este móvil todavía no tiene familia.
  ///
  /// In es, this message translates to:
  /// **'Primero crea tu grupo o únete a uno con el código QR.'**
  String get shareErrorNoFamily;

  /// Error al importar: el reloj del otro móvil va más de un día adelantado.
  ///
  /// In es, this message translates to:
  /// **'El reloj del otro móvil va adelantado. Revisa la fecha y la hora en ese móvil y vuelve a enviar la lista desde él.'**
  String get shareErrorClockDrift;

  /// Error al importar: un fichero .gifthuddle antiguo (sin firma) en una familia que ya usa el formato nuevo.
  ///
  /// In es, this message translates to:
  /// **'Este fichero es de una versión anterior de Gift Huddle. Guárdalo y pide que te envíen uno nuevo creado con la app actualizada.'**
  String get shareErrorLegacyFile;

  /// Error al importar o guardar: el móvil aún no ha pasado al formato nuevo de la familia.
  ///
  /// In es, this message translates to:
  /// **'Este móvil todavía no está al día con el grupo. Sincroniza e inténtalo de nuevo.'**
  String get shareErrorNotReady;

  /// Error al importar: el fichero es de otra generación de la lista (tras una renovación).
  ///
  /// In es, this message translates to:
  /// **'Este fichero es de una versión anterior de la lista. Pide que te envíen uno nuevo.'**
  String get shareErrorGeneration;

  /// Error al importar: el autor del fichero está revocado.
  ///
  /// In es, this message translates to:
  /// **'Este fichero lo guardó un móvil que ya no es del grupo. No se ha añadido nada.'**
  String get shareErrorRevokedWriter;

  /// Error al importar: falta la clave del fichero; queda guardado y se vuelve a probar al sincronizar.
  ///
  /// In es, this message translates to:
  /// **'Todavía no se puede abrir este fichero. Se ha guardado y se volverá a intentar cuando sincronices.'**
  String get shareErrorMissingKey;

  /// Error al importar: falta la clave o el autor aún no está confirmado en este móvil, y el fichero no se ha guardado.
  ///
  /// In es, this message translates to:
  /// **'Todavía no se puede abrir este fichero. Sincroniza y vuelve a abrirlo.'**
  String get shareErrorSyncAndReopen;

  /// Error al guardar: el móvil está pendiente de aprobar o ya no es de la familia.
  ///
  /// In es, this message translates to:
  /// **'Este móvil aún no puede guardar copias. Otro móvil del grupo tiene que aprobarlo primero.'**
  String get shareErrorNotAllowed;

  /// Error al emparejar: el texto del QR no es válido.
  ///
  /// In es, this message translates to:
  /// **'Este código QR no es de Gift Huddle.'**
  String get pairErrorInvalidCode;

  /// Título de la pantalla de bloqueo.
  ///
  /// In es, this message translates to:
  /// **'Introduce tu PIN'**
  String get lockEnterPin;

  /// Etiqueta accesible de los puntos del PIN; {count} es cuántos dígitos hay escritos y {total} cuántos tiene como máximo.
  ///
  /// In es, this message translates to:
  /// **'PIN: {count} de {total} dígitos'**
  String lockPinProgress(int count, int total);

  /// Botón de la pantalla de bloqueo que comprueba el PIN.
  ///
  /// In es, this message translates to:
  /// **'Desbloquear'**
  String get lockUnlock;

  /// Etiqueta accesible de la tecla de borrar del teclado numérico.
  ///
  /// In es, this message translates to:
  /// **'Borrar'**
  String get lockBackspace;

  /// Etiqueta accesible del botón de desbloqueo biométrico.
  ///
  /// In es, this message translates to:
  /// **'Usar huella o rostro'**
  String get lockBiometric;

  /// Motivo que enseña el sistema al pedir la huella o el rostro.
  ///
  /// In es, this message translates to:
  /// **'Desbloquea Gift Huddle'**
  String get lockBiometricReason;

  /// Aviso bajo el ajuste de desbloqueo con huella o rostro: avisa de que sirve cualquier huella o cara dada de alta en el móvil.
  ///
  /// In es, this message translates to:
  /// **'Cualquier huella o cara registrada en el móvil podrá abrir la app.'**
  String get lockBiometricNotice;

  /// Etiqueta accesible del botón de desbloqueo biométrico en iOS; {name} es Face ID o Touch ID.
  ///
  /// In es, this message translates to:
  /// **'Usar {name}'**
  String lockBiometricNamed(String name);

  /// Pista bajo el teclado de bloqueo en iOS; {name} es Face ID o Touch ID.
  ///
  /// In es, this message translates to:
  /// **'Toca el botón de {name} para desbloquear la app'**
  String lockBiometricHintNamed(String name);

  /// Aviso bajo el ajuste de desbloqueo con Face ID (iOS).
  ///
  /// In es, this message translates to:
  /// **'Cualquier persona que tenga la cara registrada en Face ID podrá abrir la app.'**
  String get lockBiometricNoticeFace;

  /// Aviso bajo el ajuste de desbloqueo con Touch ID (iOS).
  ///
  /// In es, this message translates to:
  /// **'Cualquier persona que tenga una huella registrada en Touch ID podrá abrir la app.'**
  String get lockBiometricNoticeTouch;

  /// Título del aviso tras crear el PIN en iOS; {name} es Face ID o Touch ID.
  ///
  /// In es, this message translates to:
  /// **'¿Activar {name}?'**
  String pinBiometricOfferTitleNamed(String name);

  /// Aviso en iOS cuando no hay Face ID ni Touch ID configurados.
  ///
  /// In es, this message translates to:
  /// **'Este móvil no tiene Face ID ni Touch ID configurados.'**
  String get securityBiometricsUnavailableIos;

  /// Error al activar la biometría en iOS; {name} es Face ID o Touch ID.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido activar. Comprueba que {name} esté configurado en los Ajustes del móvil.'**
  String securityBiometricsFailedNamed(String name);

  /// Título del aviso al cerrar el editor de regalos con cambios sin guardar.
  ///
  /// In es, this message translates to:
  /// **'¿Descartar los cambios?'**
  String get giftDiscardTitle;

  /// Cuerpo del aviso al cerrar el editor de regalos con cambios sin guardar.
  ///
  /// In es, this message translates to:
  /// **'Los cambios de este regalo todavía no se han guardado.'**
  String get giftDiscardBody;

  /// Cuerpo del aviso al cerrar el editor de deseos con cambios sin guardar.
  ///
  /// In es, this message translates to:
  /// **'Los cambios de este deseo todavía no se han guardado.'**
  String get wishDiscardBody;

  /// Sección plegable del editor de regalos con los campos opcionales (precio real, tienda, enlace, talla, nota).
  ///
  /// In es, this message translates to:
  /// **'Más detalles'**
  String get giftMoreDetails;

  /// Campo del precio real, dentro de «Más detalles».
  ///
  /// In es, this message translates to:
  /// **'Precio real'**
  String get giftFieldActualPrice;

  /// Botón destructivo que descarta los cambios sin guardar.
  ///
  /// In es, this message translates to:
  /// **'Descartar'**
  String get actionDiscard;

  /// Botón que cierra el aviso y deja seguir editando el regalo.
  ///
  /// In es, this message translates to:
  /// **'Seguir editando'**
  String get giftKeepEditing;

  /// Mensaje de la pantalla que tapa la app cuando falla la lectura del estado del bloqueo.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido comprobar el bloqueo.'**
  String get lockLoadError;

  /// Botón que repite la lectura del bloqueo tras un fallo.
  ///
  /// In es, this message translates to:
  /// **'Reintentar'**
  String get lockRetry;

  /// Aviso tras un PIN equivocado; {count} son los intentos que quedan antes de la espera.
  ///
  /// In es, this message translates to:
  /// **'PIN incorrecto. {count, plural, one{Queda {count} intento} other{Quedan {count} intentos}} antes de tener que esperar.'**
  String lockWrongPin(int count);

  /// Aviso tras un PIN equivocado cuando ya toca esperar.
  ///
  /// In es, this message translates to:
  /// **'PIN incorrecto.'**
  String get lockWrongPinNow;

  /// Aviso de espera tras demasiados fallos; {time} es el tiempo que falta, como 0:30.
  ///
  /// In es, this message translates to:
  /// **'Demasiados intentos. Inténtalo de nuevo en {time}.'**
  String lockWait(String time);

  /// Título de la pantalla para crear el PIN.
  ///
  /// In es, this message translates to:
  /// **'Crea un PIN'**
  String get pinSetupTitle;

  /// Explicación bajo el título al crear el PIN.
  ///
  /// In es, this message translates to:
  /// **'De 4 a 6 dígitos. Protege tu lista en este móvil.'**
  String get pinSetupMessage;

  /// Título del segundo paso al crear el PIN.
  ///
  /// In es, this message translates to:
  /// **'Repite el PIN'**
  String get pinConfirmTitle;

  /// Aviso al confirmar un PIN distinto del primero.
  ///
  /// In es, this message translates to:
  /// **'Los PIN no coinciden. Inténtalo de nuevo.'**
  String get pinMismatch;

  /// Botón del primer paso al crear el PIN.
  ///
  /// In es, this message translates to:
  /// **'Continuar'**
  String get pinContinue;

  /// Botón del segundo paso al crear el PIN.
  ///
  /// In es, this message translates to:
  /// **'Guardar PIN'**
  String get pinSave;

  /// Botón para dejar el PIN para más tarde en el primer uso.
  ///
  /// In es, this message translates to:
  /// **'Ahora no'**
  String get pinSkip;

  /// Título del aviso que se ofrece al crear el PIN en un móvil con huella o rostro.
  ///
  /// In es, this message translates to:
  /// **'¿Activar huella o rostro?'**
  String get pinBiometricOfferTitle;

  /// Botón que activa la huella o el rostro al crear el PIN.
  ///
  /// In es, this message translates to:
  /// **'Activar'**
  String get pinBiometricOfferEnable;

  /// Botón que guarda lo que se edita.
  ///
  /// In es, this message translates to:
  /// **'Guardar'**
  String get actionSave;

  /// Botón que cierra sin guardar.
  ///
  /// In es, this message translates to:
  /// **'Cancelar'**
  String get actionCancel;

  /// Botón que borra, tras confirmar.
  ///
  /// In es, this message translates to:
  /// **'Borrar'**
  String get actionDelete;

  /// Botón para pasar al paso siguiente del primer uso.
  ///
  /// In es, this message translates to:
  /// **'Siguiente'**
  String get actionNext;

  /// Etiqueta accesible del botón de volver.
  ///
  /// In es, this message translates to:
  /// **'Atrás'**
  String get actionBack;

  /// Etiqueta de un botón que abre la edición.
  ///
  /// In es, this message translates to:
  /// **'Editar'**
  String get actionEdit;

  /// Botón o etiqueta accesible para cerrar una pantalla o un aviso.
  ///
  /// In es, this message translates to:
  /// **'Cerrar'**
  String get actionClose;

  /// Botón que cierra una hoja o un aviso informativo.
  ///
  /// In es, this message translates to:
  /// **'Hecho'**
  String get actionDone;

  /// Botón que archiva una persona, quien regala o una ocasión.
  ///
  /// In es, this message translates to:
  /// **'Archivar'**
  String get actionArchive;

  /// Botón que recupera algo archivado.
  ///
  /// In es, this message translates to:
  /// **'Recuperar'**
  String get actionRestore;

  /// Acción del aviso tras cambiar el estado de un regalo.
  ///
  /// In es, this message translates to:
  /// **'Deshacer'**
  String get actionUndo;

  /// Etiqueta del campo del nombre.
  ///
  /// In es, this message translates to:
  /// **'Nombre'**
  String get fieldName;

  /// Error cuando falta el nombre.
  ///
  /// In es, this message translates to:
  /// **'Escribe un nombre.'**
  String get fieldNameRequired;

  /// Campo del regalo: la persona que lo recibe.
  ///
  /// In es, this message translates to:
  /// **'Para quién'**
  String get fieldFor;

  /// Campo y filtro: quién regala.
  ///
  /// In es, this message translates to:
  /// **'Quién regala'**
  String get fieldGiver;

  /// Campo y filtro: la ocasión del regalo.
  ///
  /// In es, this message translates to:
  /// **'Ocasión'**
  String get fieldOccasion;

  /// Campo y filtro: el estado del regalo.
  ///
  /// In es, this message translates to:
  /// **'Estado'**
  String get fieldStatus;

  /// Número de regalos.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, =0{Sin regalos} one{{count} regalo} other{{count} regalos}}'**
  String giftCount(int count);

  /// Edad de una persona.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{{count} año} other{{count} años}}'**
  String ageYears(int count);

  /// Nombre de este móvil si no se escribe otro; lo ve el otro móvil al emparejar.
  ///
  /// In es, this message translates to:
  /// **'Mi móvil'**
  String get deviceNameDefault;

  /// Nombre de quien regala que se crea al empezar: la propia casa.
  ///
  /// In es, this message translates to:
  /// **'Nosotros'**
  String get giverUs;

  /// Etiqueta y campo: lo que regala esta persona cuenta como gasto de casa y entra en el presupuesto.
  ///
  /// In es, this message translates to:
  /// **'Cuenta como gasto de casa'**
  String get giverHouseholdPays;

  /// Explicación bajo el interruptor «Cuenta como gasto de casa».
  ///
  /// In es, this message translates to:
  /// **'Sus regalos suman en el gasto de la casa.'**
  String get giverHouseholdPaysHint;

  /// Texto junto al número de la cuenta atrás de un cumpleaños.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{día para el cumpleaños de {name}} other{días para el cumpleaños de {name}}}'**
  String countdownDaysForBirthday(int count, String name);

  /// Progreso del primer uso.
  ///
  /// In es, this message translates to:
  /// **'Paso {step} de {total}'**
  String onboardingStepOf(int step, int total);

  /// Título de la primera pantalla del primer uso.
  ///
  /// In es, this message translates to:
  /// **'Te damos la bienvenida a Gift Huddle'**
  String get obWelcomeTitle;

  /// Qué es la app, en una frase.
  ///
  /// In es, this message translates to:
  /// **'Apunta quién regala qué y a quién. Así nadie repite regalo y nadie se queda sin el suyo.'**
  String get obWelcomeBody;

  /// Aviso de privacidad de la bienvenida.
  ///
  /// In es, this message translates to:
  /// **'Sin cuentas. Si sincronizáis dos móviles o conectáis la web, la lista viaja cifrada. El servidor no puede leerla.'**
  String get obWelcomePrivacy;

  /// Campo con el nombre de este móvil.
  ///
  /// In es, this message translates to:
  /// **'Nombre de este móvil'**
  String get obDeviceNameLabel;

  /// Explicación del nombre de este móvil.
  ///
  /// In es, this message translates to:
  /// **'Este nombre aparecerá en el otro móvil. Puedes cambiarlo.'**
  String get obDeviceNameHint;

  /// Botón de la bienvenida.
  ///
  /// In es, this message translates to:
  /// **'Empezar'**
  String get obStart;

  /// Pregunta sobre el botón «Escanear el QR» de la bienvenida.
  ///
  /// In es, this message translates to:
  /// **'¿Ya tenéis una lista?'**
  String get obHaveListTitle;

  /// Título del paso de personas.
  ///
  /// In es, this message translates to:
  /// **'¿A quién le regaláis?'**
  String get obPeopleTitle;

  /// Explicación del paso de personas.
  ///
  /// In es, this message translates to:
  /// **'Añade a las personas a las que regaláis: pareja, hermanos, sobrinos, niños… Hace falta al menos una.'**
  String get obPeopleBody;

  /// Botón para añadir una persona.
  ///
  /// In es, this message translates to:
  /// **'Añadir persona'**
  String get obPeopleAdd;

  /// Aviso cuando no hay ninguna persona en el primer uso.
  ///
  /// In es, this message translates to:
  /// **'Añade al menos una persona para seguir.'**
  String get obPeopleNeedOne;

  /// Etiqueta accesible del botón de quitar de la lista del primer uso.
  ///
  /// In es, this message translates to:
  /// **'Quitar {name}'**
  String obRemove(String name);

  /// Título del paso de quién regala.
  ///
  /// In es, this message translates to:
  /// **'¿Quién regala?'**
  String get obGiversTitle;

  /// Explicación del paso de quién regala.
  ///
  /// In es, this message translates to:
  /// **'«Nosotros» ya está en la lista para los regalos que cuentan como gasto de casa. También puedes añadir a los abuelos, los tíos…'**
  String get obGiversBody;

  /// Título de los botones de sugerencia.
  ///
  /// In es, this message translates to:
  /// **'Sugerencias'**
  String get obGiversSuggestions;

  /// Sugerencia de quién regala.
  ///
  /// In es, this message translates to:
  /// **'Abuelos'**
  String get obGiverGrandparents;

  /// Sugerencia de quién regala.
  ///
  /// In es, this message translates to:
  /// **'Tíos'**
  String get obGiverUncles;

  /// Sugerencia de quién regala.
  ///
  /// In es, this message translates to:
  /// **'Amigos'**
  String get obGiverFriends;

  /// Etiqueta accesible de un botón de sugerencia.
  ///
  /// In es, this message translates to:
  /// **'Añadir {name}'**
  String obAddNamed(String name);

  /// Título de la hoja y botón para dar de alta a quien regala.
  ///
  /// In es, this message translates to:
  /// **'Añadir quién regala'**
  String get giverNew;

  /// Título de la hoja para cambiar a quien regala.
  ///
  /// In es, this message translates to:
  /// **'Editar quién regala'**
  String get giverEdit;

  /// Ejemplo en el campo del nombre de quien regala.
  ///
  /// In es, this message translates to:
  /// **'Abuelos, Tía Nora y Leo…'**
  String get giverNameHint;

  /// Título del paso de ocasiones.
  ///
  /// In es, this message translates to:
  /// **'¿Cuándo hay regalos?'**
  String get obOccasionsTitle;

  /// Explicación del paso de ocasiones.
  ///
  /// In es, this message translates to:
  /// **'Elige cuándo hacéis regalos. Si indicas la fecha de nacimiento de alguien, aparecerá su cumpleaños.'**
  String get obOccasionsBody;

  /// Cabecera de la lista de cumpleaños del primer uso.
  ///
  /// In es, this message translates to:
  /// **'Cumpleaños (se crean solos)'**
  String get obBirthdaysSection;

  /// Aviso cuando ninguna persona tiene cumpleaños.
  ///
  /// In es, this message translates to:
  /// **'Si añades la fecha de nacimiento de alguien, su cumpleaños aparecerá aquí.'**
  String get obNoBirthdays;

  /// Cabecera de las ocasiones añadidas a mano.
  ///
  /// In es, this message translates to:
  /// **'Otras fechas'**
  String get obOtherOccasions;

  /// Botón para añadir una ocasión en el primer uso.
  ///
  /// In es, this message translates to:
  /// **'Añadir otra fecha'**
  String get obAddOccasion;

  /// Título del paso del PIN.
  ///
  /// In es, this message translates to:
  /// **'Bloquea la app'**
  String get obPinTitle;

  /// Explicación del paso del PIN.
  ///
  /// In es, this message translates to:
  /// **'Crea un PIN para que nadie vea los regalos si coge el móvil. Podrás cambiarlo en Ajustes.'**
  String get obPinBody;

  /// Botón del paso del PIN.
  ///
  /// In es, this message translates to:
  /// **'Crear PIN'**
  String get obPinCreate;

  /// Texto del botón mientras se guarda todo.
  ///
  /// In es, this message translates to:
  /// **'Preparando tu lista…'**
  String get obFinishing;

  /// Error al terminar el primer uso.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido guardar. Inténtalo de nuevo.'**
  String get obSaveError;

  /// Título de la hoja para añadir una persona.
  ///
  /// In es, this message translates to:
  /// **'Nueva persona'**
  String get personNew;

  /// Título de la hoja y etiqueta del botón para cambiar una persona.
  ///
  /// In es, this message translates to:
  /// **'Editar persona'**
  String get personEdit;

  /// Grupo de muestras de color de una persona.
  ///
  /// In es, this message translates to:
  /// **'Color'**
  String get personColor;

  /// Campo libre con la relación: pareja, hermano, sobrina…
  ///
  /// In es, this message translates to:
  /// **'Relación (opcional)'**
  String get personRelation;

  /// Ejemplo del campo de relación.
  ///
  /// In es, this message translates to:
  /// **'Pareja, hermano, sobrina…'**
  String get personRelationHint;

  /// Título del campo de cumpleaños.
  ///
  /// In es, this message translates to:
  /// **'Cumpleaños (opcional)'**
  String get personBirthday;

  /// Botón que abre el selector de fecha.
  ///
  /// In es, this message translates to:
  /// **'Elegir fecha'**
  String get personBirthdayPick;

  /// Cuando no hay fecha de cumpleaños.
  ///
  /// In es, this message translates to:
  /// **'Sin fecha'**
  String get personBirthdayNone;

  /// Etiqueta accesible del botón que quita la fecha.
  ///
  /// In es, this message translates to:
  /// **'Quitar fecha'**
  String get personBirthdayClear;

  /// Casilla para guardar solo el día y el mes.
  ///
  /// In es, this message translates to:
  /// **'No guardar el año'**
  String get personBirthdayNoYear;

  /// Regalos de una persona que faltan por comprar.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{falta {count} por comprar} other{faltan {count} por comprar}}'**
  String personPendingBuy(int count);

  /// Todos los regalos de una persona están comprados.
  ///
  /// In es, this message translates to:
  /// **'todo comprado'**
  String get personAllBought;

  /// Botón flotante de la lista.
  ///
  /// In es, this message translates to:
  /// **'Añadir regalo'**
  String get giftAdd;

  /// Regalos sin ocasión.
  ///
  /// In es, this message translates to:
  /// **'Sin ocasión'**
  String get giftNoOccasion;

  /// Estado vacío de la lista de una persona.
  ///
  /// In es, this message translates to:
  /// **'Aún no hay regalos para {name}'**
  String giftsEmptyTitle(String name);

  /// Explicación del estado vacío de la lista de una persona.
  ///
  /// In es, this message translates to:
  /// **'Apunta una idea, aunque todavía no sepas qué comprar.'**
  String get giftsEmptyMessage;

  /// Explicación del estado vacío de la lista de quien solo regala (no recibe regalos).
  ///
  /// In es, this message translates to:
  /// **'Esta persona solo regala, así que su lista está vacía.'**
  String get giftsEmptyOnlyGivesMessage;

  /// No description provided for @giftsHiddenTitle.
  ///
  /// In es, this message translates to:
  /// **'Regalos ocultos'**
  String get giftsHiddenTitle;

  /// No description provided for @giftsHiddenBody.
  ///
  /// In es, this message translates to:
  /// **'Este móvil ya no está en el grupo. Para verlos, conéctalo de nuevo en persona con otro móvil del grupo.'**
  String get giftsHiddenBody;

  /// Lo que va donde irían los regalos mientras se comprueba un cambio en los móviles de la familia. Sale pasados 300 ms; el lector de pantalla lo anuncia una vez.
  ///
  /// In es, this message translates to:
  /// **'Actualizando la lista…'**
  String get giftsUpdatingList;

  /// Lo mismo, donde iría la cifra de regalos de una fila.
  ///
  /// In es, this message translates to:
  /// **'Actualizando…'**
  String get giftsUpdatingShort;

  /// Donde iría la cifra de regalos de una fila cuando no se pueden leer.
  ///
  /// In es, this message translates to:
  /// **'Lista no disponible'**
  String get giftsUnavailableShort;

  /// Título cuando no se pueden leer los regalos en este móvil.
  ///
  /// In es, this message translates to:
  /// **'Ahora no se puede leer la lista'**
  String get giftsUnavailableTitle;

  /// Explicación bajo giftsUnavailableTitle. «Reintentar» es el botón healthRetry.
  ///
  /// In es, this message translates to:
  /// **'Los regalos no se han borrado. Toca «Reintentar»; si sigue igual, cierra la app y vuelve a abrirla.'**
  String get giftsUnavailableBody;

  /// Etiqueta de un regalo sorpresa.
  ///
  /// In es, this message translates to:
  /// **'Sorpresa'**
  String get giftTagSurprise;

  /// Etiqueta de un regalo que alguien ha pedido.
  ///
  /// In es, this message translates to:
  /// **'Encargo'**
  String get giftTagRequest;

  /// Línea de un regalo encargado.
  ///
  /// In es, this message translates to:
  /// **'Lo pidió {name}'**
  String giftRequestedBy(String name);

  /// Línea con la talla o la edad.
  ///
  /// In es, this message translates to:
  /// **'Talla o edad: {size}'**
  String giftSizeLine(String size);

  /// Precio real y previsto de un regalo.
  ///
  /// In es, this message translates to:
  /// **'{actual} (previsto {planned})'**
  String giftPriceActualPlanned(String actual, String planned);

  /// Aviso tras cambiar el estado de un regalo.
  ///
  /// In es, this message translates to:
  /// **'{item}: {status}'**
  String giftStatusChanged(String item, String status);

  /// Título del selector de estados.
  ///
  /// In es, this message translates to:
  /// **'Estado de {item}'**
  String giftStatusPickerTitle(String item);

  /// Palabra entre lo gastado y lo previsto: «72 € de 145 €».
  ///
  /// In es, this message translates to:
  /// **'de'**
  String get budgetOf;

  /// Mini presupuesto del gasto de casa en total.
  ///
  /// In es, this message translates to:
  /// **'Gasto de casa · total'**
  String get budgetHouseTotal;

  /// Palabra delante de lo comprado en la tira de una persona o del gasto de casa: «Comprado 809 € de 879 €».
  ///
  /// In es, this message translates to:
  /// **'Comprado'**
  String get budgetBought;

  /// Etiqueta accesible de la barra de lo comprado sobre el total de los regalos.
  ///
  /// In es, this message translates to:
  /// **'Comprado: {bought} de {total}'**
  String budgetBoughtBarLabel(String bought, String total);

  /// Etiqueta accesible de una barra de presupuesto.
  ///
  /// In es, this message translates to:
  /// **'Gastado: {spent} de {planned}'**
  String budgetBarLabel(String spent, String planned);

  /// Botón que abre los filtros.
  ///
  /// In es, this message translates to:
  /// **'Filtros'**
  String get filtersButton;

  /// Título de la hoja de filtros.
  ///
  /// In es, this message translates to:
  /// **'Filtrar regalos'**
  String get filtersSheetTitle;

  /// Filtro de ocasión sin limitar.
  ///
  /// In es, this message translates to:
  /// **'Todas'**
  String get filterAnyOccasion;

  /// Filtro de quién regala sin limitar.
  ///
  /// In es, this message translates to:
  /// **'Todos'**
  String get filterAnyGiver;

  /// Filtro de estado sin limitar.
  ///
  /// In es, this message translates to:
  /// **'Todos'**
  String get filterAnyStatus;

  /// Filtro: regalos que son una idea o están decididos.
  ///
  /// In es, this message translates to:
  /// **'Falta comprar'**
  String get filterNeedsBuy;

  /// Filtro: regalos que ya han llegado y no están envueltos.
  ///
  /// In es, this message translates to:
  /// **'Falta envolver'**
  String get filterNeedsWrap;

  /// Etiqueta accesible de un filtro activo.
  ///
  /// In es, this message translates to:
  /// **'Quitar filtro {name}'**
  String filterRemove(String name);

  /// Botón que quita todos los filtros.
  ///
  /// In es, this message translates to:
  /// **'Quitar filtros'**
  String get filterClear;

  /// Aviso cuando los filtros no dejan ningún regalo.
  ///
  /// In es, this message translates to:
  /// **'Ningún regalo coincide con los filtros.'**
  String get filterNoResults;

  /// Título del editor de un regalo nuevo.
  ///
  /// In es, this message translates to:
  /// **'Nuevo regalo'**
  String get giftEditorNewTitle;

  /// Título del editor de un regalo existente.
  ///
  /// In es, this message translates to:
  /// **'Editar regalo'**
  String get giftEditorEditTitle;

  /// Editor de un regalo abierto desde el botón Añadir regalo cuando aún no hay ninguna persona: invita a crearla.
  ///
  /// In es, this message translates to:
  /// **'Añade primero a la persona que recibirá el regalo.'**
  String get giftEditorNoPeople;

  /// Error del editor de regalo cuando se intenta guardar sin haber elegido persona.
  ///
  /// In es, this message translates to:
  /// **'Elige para quién es el regalo.'**
  String get giftRecipientRequired;

  /// Aviso tras guardar un regalo nuevo desde el botón Añadir regalo de Personas u Ocasiones.
  ///
  /// In es, this message translates to:
  /// **'Regalo añadido a la lista de {name}'**
  String giftAddedNotice(String name);

  /// Acción del aviso de regalo añadido: abre la lista de esa persona.
  ///
  /// In es, this message translates to:
  /// **'Ver'**
  String get giftAddedView;

  /// Campo con el nombre del regalo.
  ///
  /// In es, this message translates to:
  /// **'Regalo'**
  String get giftFieldTitle;

  /// Ejemplo del campo del regalo.
  ///
  /// In es, this message translates to:
  /// **'Pijama de astronautas, talla 8'**
  String get giftFieldTitleHint;

  /// Error cuando falta el nombre del regalo.
  ///
  /// In es, this message translates to:
  /// **'Escribe qué regalo es.'**
  String get giftFieldTitleRequired;

  /// Cabecera de los campos de precio.
  ///
  /// In es, this message translates to:
  /// **'Precio'**
  String get giftPriceSection;

  /// Precio previsto.
  ///
  /// In es, this message translates to:
  /// **'Previsto'**
  String get giftFieldPlanned;

  /// Precio real.
  ///
  /// In es, this message translates to:
  /// **'Real'**
  String get giftFieldActual;

  /// Error de un precio mal escrito.
  ///
  /// In es, this message translates to:
  /// **'Escribe un importe, por ejemplo 12,50.'**
  String get giftPriceInvalid;

  /// Campo de la tienda.
  ///
  /// In es, this message translates to:
  /// **'Tienda'**
  String get giftFieldStore;

  /// Campo del enlace al regalo.
  ///
  /// In es, this message translates to:
  /// **'Enlace'**
  String get giftFieldUrl;

  /// Botón y ayuda que abren en el navegador el enlace de un regalo.
  ///
  /// In es, this message translates to:
  /// **'Abrir enlace'**
  String get giftLinkOpen;

  /// Aviso cuando el enlace de un regalo no se puede abrir: se copia al portapapeles.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido abrir el navegador. Enlace copiado.'**
  String get giftLinkCopied;

  /// Campo de nota.
  ///
  /// In es, this message translates to:
  /// **'Nota'**
  String get giftFieldNote;

  /// Campo de la talla o la edad del juguete.
  ///
  /// In es, this message translates to:
  /// **'Talla o edad'**
  String get giftFieldSize;

  /// Interruptor de encargo.
  ///
  /// In es, this message translates to:
  /// **'Es un encargo: lo pidió alguien'**
  String get giftRequestSwitch;

  /// Campo: quién pidió el regalo.
  ///
  /// In es, this message translates to:
  /// **'Quién lo pidió'**
  String get giftRequestedByField;

  /// Opción para escribir un nombre que no está en la lista.
  ///
  /// In es, this message translates to:
  /// **'Otra persona…'**
  String get giftRequestedByOther;

  /// Campo del nombre libre de quien pidió el regalo.
  ///
  /// In es, this message translates to:
  /// **'Nombre de quien lo pidió'**
  String get giftRequestedByName;

  /// Campo con la nota del encargo.
  ///
  /// In es, this message translates to:
  /// **'Nota del encargo'**
  String get giftRequestNote;

  /// Interruptor de sorpresa.
  ///
  /// In es, this message translates to:
  /// **'Es una sorpresa'**
  String get giftSurpriseSwitch;

  /// Explicación del interruptor de sorpresa.
  ///
  /// In es, this message translates to:
  /// **'Añade una etiqueta para recordar que nadie debe comentarlo delante de quien lo recibe. No cambia quién puede verlo en la app.'**
  String get giftSurpriseHint;

  /// Botón que elimina el regalo.
  ///
  /// In es, this message translates to:
  /// **'Eliminar regalo'**
  String get giftDelete;

  /// Título del diálogo que pregunta antes de eliminar un regalo.
  ///
  /// In es, this message translates to:
  /// **'¿Eliminar «{name}»?'**
  String confirmDeleteTitle(String name);

  /// Consecuencia de eliminar un regalo, en el diálogo de confirmación.
  ///
  /// In es, this message translates to:
  /// **'Se elimina también en los móviles de tu grupo.'**
  String get confirmDeleteBody;

  /// Línea de la cabecera de una persona: lo comprado de su próxima ocasión.
  ///
  /// In es, this message translates to:
  /// **'{occasion} · {done} de {total} {total, plural, one{comprado} other{comprados}}'**
  String personCompletionProgress(String occasion, int done, int total);

  /// Línea de la cabecera de una persona cuando ya tiene todo comprado.
  ///
  /// In es, this message translates to:
  /// **'Todo comprado para {occasion}'**
  String personCompletionDone(String occasion);

  /// Error al guardar un regalo.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido guardar el regalo. Inténtalo de nuevo.'**
  String get giftSaveError;

  /// Título del aviso de duplicado al guardar.
  ///
  /// In es, this message translates to:
  /// **'Posible duplicado'**
  String get giftDuplicateTitle;

  /// Texto del aviso de duplicado al guardar.
  ///
  /// In es, this message translates to:
  /// **'Puede que este regalo ya esté en la lista de {person} como «{title}». Quién regala: {giver}.'**
  String giftDuplicateBody(String title, String person, String giver);

  /// Botón que guarda aunque haya un posible duplicado.
  ///
  /// In es, this message translates to:
  /// **'Guardar igualmente'**
  String get giftDuplicateSave;

  /// Botón que lleva a revisar un posible duplicado.
  ///
  /// In es, this message translates to:
  /// **'Revisar'**
  String get giftDuplicateReview;

  /// Subtítulo de la pantalla Familia.
  ///
  /// In es, this message translates to:
  /// **'Quién regala qué a cada persona'**
  String get familySubtitle;

  /// Cabecera de la primera columna de la rejilla.
  ///
  /// In es, this message translates to:
  /// **'Regala'**
  String get familyGiverHeader;

  /// Celda de la rejilla con regalos sin precio.
  ///
  /// In es, this message translates to:
  /// **'Sin precio'**
  String get familyNoPrice;

  /// Celda vacía de la rejilla.
  ///
  /// In es, this message translates to:
  /// **'Nada aún'**
  String get familyNothingYet;

  /// Leyenda de la rejilla.
  ///
  /// In es, this message translates to:
  /// **'Todo comprado'**
  String get familyLegendAllBought;

  /// Leyenda de la rejilla.
  ///
  /// In es, this message translates to:
  /// **'Algo pendiente'**
  String get familyLegendPending;

  /// Leyenda de la rejilla.
  ///
  /// In es, this message translates to:
  /// **'Posible duplicado'**
  String get familyLegendDuplicate;

  /// Etiqueta accesible de una celda de la rejilla con regalos.
  ///
  /// In es, this message translates to:
  /// **'{giver} para {person}: {gifts}, {price}, {state}'**
  String familyCellLabel(
    String giver,
    String person,
    String gifts,
    String price,
    String state,
  );

  /// Etiqueta accesible de una celda vacía de la rejilla.
  ///
  /// In es, this message translates to:
  /// **'{giver} para {person}: nada todavía, añadir regalo'**
  String familyCellEmptyLabel(String giver, String person);

  /// Aviso corto de duplicado sobre la rejilla: para quién y qué regalo.
  ///
  /// In es, this message translates to:
  /// **'Posible duplicado: «{title}» para {person}'**
  String familyDuplicateBanner(String person, String title);

  /// Cuántos duplicados más hay además del que se enseña.
  ///
  /// In es, this message translates to:
  /// **'y {count} más'**
  String familyDuplicateMore(int count);

  /// Título de la hoja y etiqueta del botón para añadir una ocasión.
  ///
  /// In es, this message translates to:
  /// **'Nueva ocasión'**
  String get occasionNew;

  /// Título de la hoja para cambiar una ocasión.
  ///
  /// In es, this message translates to:
  /// **'Editar ocasión'**
  String get occasionEdit;

  /// Ejemplo del campo del nombre de una ocasión.
  ///
  /// In es, this message translates to:
  /// **'Comunión, fin de curso…'**
  String get occasionNameHint;

  /// Campo de la fecha de una ocasión.
  ///
  /// In es, this message translates to:
  /// **'Fecha'**
  String get occasionDate;

  /// Botón que abre el selector de fecha de una ocasión.
  ///
  /// In es, this message translates to:
  /// **'Elegir fecha'**
  String get occasionDatePick;

  /// Error cuando falta la fecha de una ocasión.
  ///
  /// In es, this message translates to:
  /// **'Elige una fecha.'**
  String get occasionDateRequired;

  /// Interruptor de ocasión que se repite.
  ///
  /// In es, this message translates to:
  /// **'Se repite cada año'**
  String get occasionRepeats;

  /// Aviso en la hoja de un cumpleaños.
  ///
  /// In es, this message translates to:
  /// **'La fecha sale del cumpleaños de la persona.'**
  String get occasionBirthdayDateHint;

  /// Días que faltan para una ocasión.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, =0{Hoy} one{Falta {count} día} other{Faltan {count} días}}'**
  String occasionDaysLeft(int count);

  /// Ocasión que no se repite y ya pasó.
  ///
  /// In es, this message translates to:
  /// **'Ya pasó'**
  String get occasionPassed;

  /// Fila de Ocasiones que abre el presupuesto.
  ///
  /// In es, this message translates to:
  /// **'Presupuesto de la casa'**
  String get budgetCardTitle;

  /// Descripción de la fila del presupuesto.
  ///
  /// In es, this message translates to:
  /// **'Presupuesto, gastado y lo que queda'**
  String get budgetCardHint;

  /// Cabecera de la lista de personas en una ocasión.
  ///
  /// In es, this message translates to:
  /// **'Por persona'**
  String get occasionPeopleSection;

  /// Cuántos regalos hay en casa sin envolver.
  ///
  /// In es, this message translates to:
  /// **'por envolver'**
  String get occasionToWrap;

  /// Cuántos regalos comprados no han llegado.
  ///
  /// In es, this message translates to:
  /// **'por llegar'**
  String get occasionToArrive;

  /// Aviso en una ocasión sin regalos.
  ///
  /// In es, this message translates to:
  /// **'Todavía no hay regalos para esta ocasión.'**
  String get occasionNoGifts;

  /// Una persona sin regalos en una ocasión.
  ///
  /// In es, this message translates to:
  /// **'Sin regalos todavía'**
  String get occasionNoGiftsYet;

  /// Etiqueta accesible de la barra de reparto entre ocasiones.
  ///
  /// In es, this message translates to:
  /// **'Regalos para {name} por ocasión: {parts}'**
  String occasionSplitLabel(String name, String parts);

  /// Cabecera de lo decidido sin comprar, agrupado por tienda.
  ///
  /// In es, this message translates to:
  /// **'Pendiente de comprar'**
  String get occasionPendingBuySection;

  /// Aviso cuando no hay nada pendiente de comprar.
  ///
  /// In es, this message translates to:
  /// **'No hay compras pendientes. Aquí aparecen los regalos con el estado «Decidido», agrupados por tienda.'**
  String get occasionPendingEmpty;

  /// Grupo de regalos sin tienda.
  ///
  /// In es, this message translates to:
  /// **'Sin tienda'**
  String get occasionStoreNone;

  /// Etiqueta accesible del botón de comprado.
  ///
  /// In es, this message translates to:
  /// **'Marcar como comprado: {item}'**
  String occasionMarkBought(String item);

  /// Cabecera de los regalos que son solo una idea.
  ///
  /// In es, this message translates to:
  /// **'Ideas'**
  String get occasionIdeasSection;

  /// Título de la pantalla del presupuesto.
  ///
  /// In es, this message translates to:
  /// **'Presupuesto'**
  String get budgetTitle;

  /// Subtítulo del presupuesto cuando ninguna ocasión tiene presupuesto.
  ///
  /// In es, this message translates to:
  /// **'Puedes poner un presupuesto en cada ocasión. «Gastado» suma los precios reales de los regalos que cuentan como gasto de casa. Si ya se ha comprado un regalo y falta el precio real, cuenta el previsto.'**
  String get budgetSubtitle;

  /// Subtítulo del presupuesto cuando alguna ocasión tiene presupuesto: las tres cifras solo cuentan esas.
  ///
  /// In es, this message translates to:
  /// **'Puedes poner un presupuesto en cada ocasión. Las tres cifras solo incluyen ocasiones con presupuesto. «Gastado» suma los precios reales de los regalos que cuentan como gasto de casa. Si ya se ha comprado un regalo y falta el precio real, cuenta el previsto.'**
  String get budgetSubtitleBudgeted;

  /// Número grande del presupuesto: lo previsto.
  ///
  /// In es, this message translates to:
  /// **'Previsto'**
  String get budgetPlanned;

  /// Número grande del presupuesto: lo gastado.
  ///
  /// In es, this message translates to:
  /// **'Gastado'**
  String get budgetSpent;

  /// Número grande del presupuesto: lo que queda.
  ///
  /// In es, this message translates to:
  /// **'Disponible'**
  String get budgetLeft;

  /// Número grande del presupuesto cuando se gasta más de lo previsto.
  ///
  /// In es, this message translates to:
  /// **'Te pasas'**
  String get budgetOver;

  /// Cabecera del presupuesto por persona.
  ///
  /// In es, this message translates to:
  /// **'Por persona'**
  String get budgetByPerson;

  /// Cabecera del presupuesto por ocasión.
  ///
  /// In es, this message translates to:
  /// **'Por ocasión'**
  String get budgetByOccasion;

  /// Nota al pie del presupuesto.
  ///
  /// In es, this message translates to:
  /// **'Solo suma los regalos que cuentan como gasto de casa. Los que pagan otras personas, como los abuelos, quedan fuera.'**
  String get budgetNote;

  /// Estado vacío del presupuesto.
  ///
  /// In es, this message translates to:
  /// **'Todavía no hay regalos que cuenten como gasto de casa. Activa «Cuenta como gasto de casa» en la ficha de quien regala y añade el precio previsto al regalo.'**
  String get budgetEmpty;

  /// Campo opcional del editor de ocasión.
  ///
  /// In es, this message translates to:
  /// **'Presupuesto (opcional)'**
  String get occasionBudgetField;

  /// Ayuda bajo el campo de presupuesto del editor de ocasión.
  ///
  /// In es, this message translates to:
  /// **'Lo que quieres gastar en esta ocasión. Déjalo vacío si no hay presupuesto.'**
  String get occasionBudgetHint;

  /// Cifra grande del presupuesto: lo que la familia ha puesto de presupuesto.
  ///
  /// In es, this message translates to:
  /// **'Presupuesto'**
  String get budgetFigure;

  /// Ocasión o total sin presupuesto puesto.
  ///
  /// In es, this message translates to:
  /// **'Sin presupuesto'**
  String get budgetNone;

  /// Botón para poner el presupuesto de una ocasión.
  ///
  /// In es, this message translates to:
  /// **'Poner presupuesto'**
  String get budgetSetAction;

  /// Etiqueta del botón de editar el presupuesto.
  ///
  /// In es, this message translates to:
  /// **'Cambiar presupuesto'**
  String get budgetEditAction;

  /// Etiqueta accesible del botón de poner el presupuesto de una ocasión.
  ///
  /// In es, this message translates to:
  /// **'Poner presupuesto a {name}'**
  String budgetSetFor(String name);

  /// Etiqueta accesible del botón de cambiar el presupuesto de una ocasión.
  ///
  /// In es, this message translates to:
  /// **'Cambiar el presupuesto de {name}'**
  String budgetEditFor(String name);

  /// Línea bajo las cifras: lo que quedaría si se compra lo que falta.
  ///
  /// In es, this message translates to:
  /// **'Si compras lo que falta, te quedarás con {amount}'**
  String budgetLeftIfBought(String amount);

  /// Línea bajo las cifras de Presupuesto: lo gastado en ocasiones con presupuesto para una celebración que no es la de ese presupuesto.
  ///
  /// In es, this message translates to:
  /// **'Gastado en celebraciones de otro año: {amount}.'**
  String budgetSpentOtherYears(String amount);

  /// Línea bajo las cifras de Presupuesto: lo gastado en ocasiones sin presupuesto y en regalos sin ocasión, que las tres cifras no cuentan.
  ///
  /// In es, this message translates to:
  /// **'Además, la casa ha gastado {amount} fuera de las ocasiones con presupuesto.'**
  String budgetSpentOutside(String amount);

  /// Línea bajo las cifras: lo que se pasaría si se compra lo que falta.
  ///
  /// In es, this message translates to:
  /// **'Si compras lo que falta, te pasarás {amount}'**
  String budgetOverIfBought(String amount);

  /// Título de la hoja del importe del presupuesto de una ocasión.
  ///
  /// In es, this message translates to:
  /// **'Presupuesto de {name}'**
  String budgetSheetTitle(String name);

  /// Ayuda de la hoja del presupuesto.
  ///
  /// In es, this message translates to:
  /// **'Déjalo vacío para quitar el presupuesto.'**
  String get budgetSheetHint;

  /// Pista accesible de las tarjetas del presupuesto: al pulsarlas se abren sus regalos.
  ///
  /// In es, this message translates to:
  /// **'Ver regalos'**
  String get budgetOpenGifts;

  /// Marca de una ocasión archivada en la lista del presupuesto: sus cifras se ven en su fila pero no suman en el total.
  ///
  /// In es, this message translates to:
  /// **'Archivada · no suma'**
  String get budgetArchivedTag;

  /// Botón del presupuesto cuando no hay ninguna ocasión activa: abre el editor de ocasión.
  ///
  /// In es, this message translates to:
  /// **'Crear ocasión'**
  String get budgetCreateOccasion;

  /// Entrada de Ajustes y título de la pantalla de quién regala.
  ///
  /// In es, this message translates to:
  /// **'Quién regala'**
  String get settingsGivers;

  /// Entrada de Ajustes y título de su pantalla.
  ///
  /// In es, this message translates to:
  /// **'Bloqueo'**
  String get settingsSecurity;

  /// Entrada de Ajustes y título de su pantalla.
  ///
  /// In es, this message translates to:
  /// **'Móviles del grupo'**
  String get settingsShare;

  /// Entrada de Ajustes y título de su pantalla.
  ///
  /// In es, this message translates to:
  /// **'Acerca de'**
  String get settingsAbout;

  /// Versión de la app.
  ///
  /// In es, this message translates to:
  /// **'Versión {version}'**
  String aboutVersion(String version);

  /// Texto de privacidad de Acerca de.
  ///
  /// In es, this message translates to:
  /// **'Sin cuentas ni publicidad. La lista solo sale de tu móvil si conectas otro móvil o la web, creas un código de recuperación o envías una copia. Siempre va cifrada.'**
  String get aboutPrivacy;

  /// Fila de Acerca de que abre la política de privacidad en el navegador.
  ///
  /// In es, this message translates to:
  /// **'Política de privacidad'**
  String get aboutPrivacyPolicy;

  /// Frase bajo la fila Política de privacidad de Acerca de.
  ///
  /// In es, this message translates to:
  /// **'Se abre en el navegador.'**
  String get aboutPrivacyPolicyHint;

  /// Aviso cuando la política no se puede abrir en el navegador: el enlace se copia al portapapeles.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido abrir el navegador. Enlace copiado.'**
  String get aboutPrivacyPolicyCopied;

  /// Fila de Acerca de que abre el correo de soporte en la app de correo.
  ///
  /// In es, this message translates to:
  /// **'Ayuda y soporte'**
  String get aboutSupport;

  /// Frase bajo la fila Ayuda y soporte de Acerca de.
  ///
  /// In es, this message translates to:
  /// **'Escríbenos desde tu app de correo.'**
  String get aboutSupportHint;

  /// Aviso cuando no hay app de correo: la dirección de soporte se copia al portapapeles.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido abrir el correo. Dirección copiada: {email}'**
  String aboutSupportCopied(String email);

  /// Explicación de archivar.
  ///
  /// In es, this message translates to:
  /// **'Archivar quita algo de las listas sin eliminar sus regalos; se recupera en Ajustes › Archivo. Eliminar lo borra para siempre.'**
  String get manageArchiveHint;

  /// Etiqueta accesible del botón de archivar.
  ///
  /// In es, this message translates to:
  /// **'Archivar {name}'**
  String manageArchiveLabel(String name);

  /// Etiqueta accesible del botón de recuperar.
  ///
  /// In es, this message translates to:
  /// **'Recuperar {name}'**
  String manageRestoreLabel(String name);

  /// Interruptor del PIN en Seguridad.
  ///
  /// In es, this message translates to:
  /// **'Bloqueo con PIN'**
  String get securityPinTitle;

  /// Descripción del interruptor del PIN.
  ///
  /// In es, this message translates to:
  /// **'Pide el PIN al abrir la app.'**
  String get securityPinHint;

  /// Fila para cambiar el PIN y título de su pantalla.
  ///
  /// In es, this message translates to:
  /// **'Cambiar PIN'**
  String get securityChangePin;

  /// Interruptor de la biometría.
  ///
  /// In es, this message translates to:
  /// **'Huella o rostro'**
  String get securityBiometrics;

  /// Descripción del interruptor de la biometría.
  ///
  /// In es, this message translates to:
  /// **'Abre la app sin teclear el PIN.'**
  String get securityBiometricsHint;

  /// Aviso cuando no hay biometría disponible.
  ///
  /// In es, this message translates to:
  /// **'Este móvil no tiene huella ni rostro configurados.'**
  String get securityBiometricsUnavailable;

  /// Error al activar la biometría.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido activar. Comprueba que la huella o el rostro estén configurados en el móvil.'**
  String get securityBiometricsFailed;

  /// Título de la pantalla que pide el PIN para quitarlo.
  ///
  /// In es, this message translates to:
  /// **'Quitar el PIN'**
  String get securityDisableTitle;

  /// Explicación al quitar el PIN.
  ///
  /// In es, this message translates to:
  /// **'Escribe tu PIN para quitar el bloqueo.'**
  String get securityDisablePrompt;

  /// Explicación al cambiar el PIN.
  ///
  /// In es, this message translates to:
  /// **'Escribe tu PIN actual.'**
  String get securityChangeCurrentPrompt;

  /// Aviso tras activar el PIN.
  ///
  /// In es, this message translates to:
  /// **'PIN activado.'**
  String get securityPinEnabled;

  /// Aviso tras quitar el PIN.
  ///
  /// In es, this message translates to:
  /// **'Bloqueo desactivado.'**
  String get securityPinDisabled;

  /// Aviso tras cambiar el PIN.
  ///
  /// In es, this message translates to:
  /// **'PIN cambiado.'**
  String get securityPinChanged;

  /// Nota al pie de Seguridad.
  ///
  /// In es, this message translates to:
  /// **'Sin PIN, cualquiera que coja el móvil puede ver los regalos.'**
  String get securityNote;

  /// Fila de Compartir, botón de la bienvenida y título de la pantalla de lectura.
  ///
  /// In es, this message translates to:
  /// **'Escanear el QR'**
  String get shareJoinTitle;

  /// Aviso cuando el portapapeles está vacío.
  ///
  /// In es, this message translates to:
  /// **'No hay nada que pegar. Copia antes el enlace o el texto que te enviaron.'**
  String get sharePasteEmpty;

  /// Error al enviar cambios.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido preparar el envío.'**
  String get shareSendError;

  /// Explicación de la pantalla del QR.
  ///
  /// In es, this message translates to:
  /// **'En el otro móvil abre Gift Huddle, toca «Unirme a un grupo», luego «Escanear el QR» y apunta la cámara a este código.'**
  String get showQrIntro;

  /// Aviso de no hacer captura del QR.
  ///
  /// In es, this message translates to:
  /// **'No hagas capturas de pantalla ni lo compartas: este código da acceso a toda la lista. Enséñalo solo en persona.'**
  String get showQrWarning;

  /// Etiqueta accesible del código QR.
  ///
  /// In es, this message translates to:
  /// **'Código QR para conectar otro móvil'**
  String get showQrLabel;

  /// Subtítulo de la pantalla de lectura.
  ///
  /// In es, this message translates to:
  /// **'Apunta la cámara al código QR del otro móvil. Quien te invita elige quién eres en este móvil.'**
  String get joinIntro;

  /// Texto mientras el sistema pregunta por el permiso de cámara del lector de QR (sobre fondo negro, junto a un indicador).
  ///
  /// In es, this message translates to:
  /// **'Esperando el permiso de la cámara…'**
  String get scannerWaitingPermission;

  /// Título del aviso del lector de QR cuando se ha denegado el permiso de cámara y se puede volver a pedir.
  ///
  /// In es, this message translates to:
  /// **'Hace falta la cámara'**
  String get scannerDeniedTitle;

  /// Explicación bajo el título cuando se ha denegado la cámara: para qué se usa y que no se guarda nada.
  ///
  /// In es, this message translates to:
  /// **'Solo se usa para leer el código QR; no se guarda ninguna imagen.'**
  String get scannerDeniedBody;

  /// Título del aviso del lector de QR cuando la cámara está bloqueada para siempre y solo se activa en los ajustes.
  ///
  /// In es, this message translates to:
  /// **'La cámara está bloqueada'**
  String get scannerBlockedTitle;

  /// Explicación cuando la cámara está bloqueada: hay que activarla en los ajustes del móvil.
  ///
  /// In es, this message translates to:
  /// **'El permiso de cámara está denegado. Actívalo en los ajustes del móvil para leer el código QR.'**
  String get scannerBlockedBody;

  /// Título del aviso del lector de QR cuando el sistema no contestó a la petición de la cámara.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido abrir la cámara'**
  String get scannerFailedTitle;

  /// Explicación cuando el sistema no contestó: se puede volver a intentar.
  ///
  /// In es, this message translates to:
  /// **'El móvil no ha contestado a la petición del permiso. Inténtalo de nuevo.'**
  String get scannerFailedBody;

  /// Botón del aviso del lector de QR: vuelve a pedir el permiso de cámara.
  ///
  /// In es, this message translates to:
  /// **'Reintentar'**
  String get scannerRetry;

  /// Botón del aviso del lector de QR: abre los ajustes de la app para dar el permiso de cámara.
  ///
  /// In es, this message translates to:
  /// **'Abrir ajustes'**
  String get scannerOpenSettings;

  /// Título del aviso al unirse a otra familia teniendo datos.
  ///
  /// In es, this message translates to:
  /// **'¿Volver a conectar este grupo?'**
  String get joinConflictTitle;

  /// Texto del aviso al volver a conectar un grupo teniendo datos: lo que solo está aquí se pierde, se haya enviado o no.
  ///
  /// In es, this message translates to:
  /// **'Este móvil recibirá la lista tal como está en el otro. Lo que hayas añadido o cambiado aquí y no esté en el otro móvil se perderá.'**
  String get joinConflictBody;

  /// Botón que confirma sustituir la lista.
  ///
  /// In es, this message translates to:
  /// **'Volver a conectar'**
  String get joinReplace;

  /// Título del aviso tras emparejar.
  ///
  /// In es, this message translates to:
  /// **'Móviles conectados'**
  String get joinDoneTitle;

  /// Texto del aviso tras emparejar.
  ///
  /// In es, this message translates to:
  /// **'Ya estás en el grupo de {name}. Pídele que te envíe los cambios para ver la lista.'**
  String joinDoneBody(String name);

  /// Título del aviso al abrir un fichero .gifthuddle.
  ///
  /// In es, this message translates to:
  /// **'Cambios recibidos'**
  String get incomingTitle;

  /// Resumen cuando el envío no trae nada nuevo.
  ///
  /// In es, this message translates to:
  /// **'Ya lo tenías todo al día.'**
  String get incomingNothing;

  /// Resumen cuando solo cambian personas u ocasiones.
  ///
  /// In es, this message translates to:
  /// **'Se han actualizado personas u ocasiones.'**
  String get incomingOtherChanges;

  /// Título del aviso de error al importar.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido abrir el envío'**
  String get incomingFailedTitle;

  /// Parte del resumen de un envío: regalos nuevos.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{{count} regalo nuevo} other{{count} regalos nuevos}}'**
  String importAdded(int count);

  /// Parte del resumen de un envío: regalos cambiados.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{{count} regalo modificado} other{{count} regalos modificados}}'**
  String importChanged(int count);

  /// Parte del resumen de un envío: regalos eliminados.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{{count} regalo eliminado} other{{count} regalos eliminados}}'**
  String importDeleted(int count);

  /// Fila que fuerza una sincronización.
  ///
  /// In es, this message translates to:
  /// **'Sincronizar ahora'**
  String get syncNowTitle;

  /// Fila que saca este móvil de la sincronización de la familia (si es el último, borra la copia cifrada para sincronizar) y la apaga.
  ///
  /// In es, this message translates to:
  /// **'Dejar de sincronizar'**
  String get syncStopTitle;

  /// Descripción de Dejar de sincronizar.
  ///
  /// In es, this message translates to:
  /// **'Este móvil deja de enviar y recibir cambios.'**
  String get syncStopHint;

  /// Título del aviso de confirmación de Dejar de sincronizar.
  ///
  /// In es, this message translates to:
  /// **'¿Dejar de sincronizar?'**
  String get syncStopConfirmTitle;

  /// Texto del aviso de confirmación de Dejar de sincronizar.
  ///
  /// In es, this message translates to:
  /// **'Este móvil dejará de enviar y recibir cambios. Los demás seguirán sincronizándose entre sí. Si ningún otro móvil, ni un navegador vinculado desde otro móvil, tiene acceso al grupo, se borrará la copia cifrada para sincronizar. Cada móvil conservará sus datos. Para volver a sincronizar, conecta de nuevo este móvil con otro del grupo.'**
  String get syncStopConfirmBody;

  /// Antes de dejar de sincronizar, si este móvil tiene un código.
  ///
  /// In es, this message translates to:
  /// **'El código de recuperación de este móvil dejará de funcionar.'**
  String get syncStopRecoveryNote;

  /// Antes de dejar de sincronizar, si hay alguna web conectada.
  ///
  /// In es, this message translates to:
  /// **'Se desconectarán los navegadores que vinculaste con este móvil.'**
  String get syncStopWebsNote;

  /// Aviso tras dejar de sincronizar.
  ///
  /// In es, this message translates to:
  /// **'Sincronización apagada.'**
  String get syncStopDone;

  /// Error al dejar de sincronizar.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido contactar con el servidor. Comprueba la conexión e inténtalo de nuevo.'**
  String get syncStopError;

  /// Nota de privacidad al pie de la pantalla de sincronización.
  ///
  /// In es, this message translates to:
  /// **'La lista se cifra con una clave que solo tienen los dispositivos de tu grupo. El servidor no ve nombres, regalos ni precios. Sí ve cuándo se conecta cada dispositivo y desde qué dirección IP.'**
  String get syncPrivacyNote;

  /// Estado: no hay servidor configurado.
  ///
  /// In es, this message translates to:
  /// **'La sincronización no está disponible en esta versión.'**
  String get syncStatusNotConfigured;

  /// Estado: todavía no hay familia.
  ///
  /// In es, this message translates to:
  /// **'Crea tu grupo o únete a uno para sincronizar.'**
  String get syncStatusNoFamily;

  /// Estado: la persona apagó la sincronización.
  ///
  /// In es, this message translates to:
  /// **'Apagada'**
  String get syncStatusDisabled;

  /// Estado: encendida, todavía sin sincronizar.
  ///
  /// In es, this message translates to:
  /// **'Pendiente de sincronizar'**
  String get syncStatusIdle;

  /// Estado: encendida, pero la familia aún no tiene un segundo móvil emparejado; hasta entonces no se sube nada al servidor.
  ///
  /// In es, this message translates to:
  /// **'La sincronización empezará cuando conectes otro móvil.'**
  String get syncStatusWaitingPeer;

  /// Aviso en el móvil que enseñó el QR de emparejar cuando el otro móvil ya ha entrado y no se sabe su nombre.
  ///
  /// In es, this message translates to:
  /// **'Se ha conectado otro móvil'**
  String get peerConnected;

  /// Aviso en el móvil que enseñó el QR de emparejar cuando el otro móvil ya ha entrado, con el nombre de ese móvil.
  ///
  /// In es, this message translates to:
  /// **'Se ha conectado otro móvil: {name}'**
  String peerConnectedNamed(String name);

  /// Estado: hablando con el servidor.
  ///
  /// In es, this message translates to:
  /// **'Sincronizando…'**
  String get syncStatusSyncing;

  /// Última sincronización cuando ahora no hay conexión y fue hace menos de un minuto: nunca se dice «ahora».
  ///
  /// In es, this message translates to:
  /// **'Sincronizado hace menos de 1 min'**
  String get syncStatusSyncedRecently;

  /// Estado: sincronizado hace menos de un minuto.
  ///
  /// In es, this message translates to:
  /// **'Sincronizado ahora'**
  String get syncStatusSyncedNow;

  /// Estado: sincronizado hace unos minutos.
  ///
  /// In es, this message translates to:
  /// **'Sincronizado hace {minutes} min'**
  String syncStatusSyncedMinutes(int minutes);

  /// Estado: sincronizado hace unas horas.
  ///
  /// In es, this message translates to:
  /// **'Sincronizado hace {hours} h'**
  String syncStatusSyncedHours(int hours);

  /// Estado: sincronizado hace unos días.
  ///
  /// In es, this message translates to:
  /// **'Sincronizado hace {days} d'**
  String syncStatusSyncedDays(int days);

  /// Estado: no se ha podido conectar con el servidor (sin red o bloqueado); los cambios están guardados en el móvil. No dice «sin conexión»: la app no sabe si hay internet.
  ///
  /// In es, this message translates to:
  /// **'No se puede conectar ahora. Los cambios se enviarán luego.'**
  String get syncStatusOffline;

  /// Estado: error de sincronización.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido sincronizar'**
  String get syncStatusError;

  /// Detalle del error: autenticación rechazada.
  ///
  /// In es, this message translates to:
  /// **'El servidor no acepta la clave de este grupo.'**
  String get syncIssueAuth;

  /// Detalle del error: el reloj del otro móvil va más de un día adelantado.
  ///
  /// In es, this message translates to:
  /// **'El reloj de otro móvil va adelantado. Revisa la fecha y la hora en ese móvil.'**
  String get syncIssueClockDrift;

  /// Estado de sincronización cuando los cambios locales esperan a que se corrija el reloj.
  ///
  /// In es, this message translates to:
  /// **'Revisa la fecha y la hora para enviar los cambios.'**
  String get syncUploadClockAhead;

  /// Detalle del error: el sobre pasa del límite de tamaño.
  ///
  /// In es, this message translates to:
  /// **'La lista es demasiado grande para sincronizar.'**
  String get syncIssueTooLarge;

  /// Detalle del error: fallo del servidor.
  ///
  /// In es, this message translates to:
  /// **'El servidor no responde bien. Se volverá a intentar.'**
  String get syncIssueServer;

  /// La respuesta de sincronización no cumple el protocolo.
  ///
  /// In es, this message translates to:
  /// **'La respuesta del servidor no es compatible.'**
  String get syncIssueProtocol;

  /// La lista requiere una versión posterior de Gift Huddle.
  ///
  /// In es, this message translates to:
  /// **'Actualiza Gift Huddle para sincronizar esta lista.'**
  String get syncIssueUpdateRequired;

  /// Detalle del error: límite de peticiones.
  ///
  /// In es, this message translates to:
  /// **'Demasiadas peticiones seguidas. Se volverá a intentar automáticamente.'**
  String get syncIssueRateLimited;

  /// Detalle del error: el sobre del servidor no se puede descifrar.
  ///
  /// In es, this message translates to:
  /// **'Los datos del servidor no se pueden abrir con la clave de este grupo.'**
  String get syncIssueUnreadable;

  /// Detalle del error: otro fallo.
  ///
  /// In es, this message translates to:
  /// **'Algo ha fallado. Se volverá a intentar.'**
  String get syncIssueUnknown;

  /// Fila de Compartir y título de la pantalla para invitar con un enlace.
  ///
  /// In es, this message translates to:
  /// **'Invitar a alguien'**
  String get inviteRowTitle;

  /// Fila de Compartir y título de la pantalla para entrar con un enlace de invitación.
  ///
  /// In es, this message translates to:
  /// **'Unirme con un enlace'**
  String get joinInviteRowTitle;

  /// Texto principal de la pantalla Invitar a alguien.
  ///
  /// In es, this message translates to:
  /// **'Crea un enlace para que otra persona se una a tu grupo desde su móvil, sin estar delante.'**
  String get inviteIntro;

  /// Explicación de que hará falta aprobar la petición.
  ///
  /// In es, this message translates to:
  /// **'El enlace no contiene ninguna clave. Sirve para una sola persona y caduca a las 24 horas. Cuando esa persona pida entrar, recibirás su petición con un código de 6 cifras. Tú decides si le das acceso.'**
  String get inviteHowItWorks;

  /// Botón que crea la invitación y abre la hoja de compartir.
  ///
  /// In es, this message translates to:
  /// **'Crear enlace e invitar'**
  String get inviteCreate;

  /// Aviso cuando no se puede invitar porque la sincronización no está lista.
  ///
  /// In es, this message translates to:
  /// **'Para invitar a distancia, hace falta conexión a internet y tener la sincronización encendida.'**
  String get inviteNeedSync;

  /// Botón que abre la pantalla de sincronización.
  ///
  /// In es, this message translates to:
  /// **'Encender la sincronización'**
  String get inviteGoToSync;

  /// Texto que acompaña al enlace al compartirlo.
  ///
  /// In es, this message translates to:
  /// **'Te invito a mi lista de Gift Huddle. Abre el enlace y pide entrar: {link}'**
  String inviteShareText(String link);

  /// Título mientras nadie ha pedido entrar.
  ///
  /// In es, this message translates to:
  /// **'Esperando la petición'**
  String get inviteWaitingTitle;

  /// Texto mientras nadie ha pedido entrar.
  ///
  /// In es, this message translates to:
  /// **'Cuando la otra persona pida entrar, verás su petición aquí. Puedes salir de esta pantalla. La invitación seguirá activa hasta que caduque.'**
  String get inviteWaitingBody;

  /// Cuándo caduca la invitación.
  ///
  /// In es, this message translates to:
  /// **'Caduca el {date} a las {time}'**
  String inviteExpires(DateTime date, DateTime time);

  /// Botón que vuelve a abrir la hoja de compartir con el mismo enlace.
  ///
  /// In es, this message translates to:
  /// **'Compartir el enlace otra vez'**
  String get inviteShareAgain;

  /// Botón que cancela la invitación en el servidor (invitar a otro móvil).
  ///
  /// In es, this message translates to:
  /// **'Cancelar invitación'**
  String get inviteCancel;

  /// Título cuando llega una petición de entrada.
  ///
  /// In es, this message translates to:
  /// **'{name} quiere unirse'**
  String inviteRequestTitle(String name);

  /// Explicación en la pantalla de aprobación.
  ///
  /// In es, this message translates to:
  /// **'Si no esperabas esta petición, recházala. Si los dos códigos no coinciden, no des acceso.'**
  String get inviteRequestBody;

  /// Etiqueta del código de 6 cifras.
  ///
  /// In es, this message translates to:
  /// **'Código de verificación'**
  String get inviteCodeLabel;

  /// Botón que da acceso tras comparar el código con la otra persona.
  ///
  /// In es, this message translates to:
  /// **'Los códigos coinciden, dar acceso'**
  String get inviteAccept;

  /// Botón que rechaza la petición de entrada.
  ///
  /// In es, this message translates to:
  /// **'Rechazar'**
  String get inviteReject;

  /// Título tras aceptar.
  ///
  /// In es, this message translates to:
  /// **'Invitación aceptada'**
  String get inviteApprovedTitle;

  /// Texto tras dar acceso.
  ///
  /// In es, this message translates to:
  /// **'{name} ya puede entrar: su móvil está recogiendo la clave.'**
  String inviteApprovedBody(String name);

  /// Texto tras rechazar o cancelar.
  ///
  /// In es, this message translates to:
  /// **'La invitación se ha cancelado. El enlace ya no sirve.'**
  String get inviteRejectedBody;

  /// Texto cuando la invitación caducó.
  ///
  /// In es, this message translates to:
  /// **'La invitación ha caducado.'**
  String get inviteExpiredBody;

  /// Botón para empezar otra invitación.
  ///
  /// In es, this message translates to:
  /// **'Invitar a otra persona'**
  String get inviteNew;

  /// Error de red al invitar.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido conectar con el servidor. Inténtalo de nuevo.'**
  String get inviteErrorNetwork;

  /// Otro error al invitar.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido completar la invitación. Inténtalo de nuevo.'**
  String get inviteErrorUnknown;

  /// Texto principal de la pantalla Unirme con un enlace.
  ///
  /// In es, this message translates to:
  /// **'Pega el enlace que te enviaron. Quien te invitó tendrá que aceptar tu petición.'**
  String get joinInviteIntro;

  /// Campo donde se pega el enlace.
  ///
  /// In es, this message translates to:
  /// **'Enlace de invitación'**
  String get joinInviteFieldLabel;

  /// Botón que pega el portapapeles en el campo del enlace.
  ///
  /// In es, this message translates to:
  /// **'Pegar'**
  String get joinInvitePaste;

  /// Botón que envía la petición de entrada.
  ///
  /// In es, this message translates to:
  /// **'Pedir entrada'**
  String get joinInviteAsk;

  /// Error: el texto pegado no es una invitación.
  ///
  /// In es, this message translates to:
  /// **'Este texto no es un enlace de invitación de Gift Huddle.'**
  String get joinInviteBadLink;

  /// Error: no hay servidor configurado.
  ///
  /// In es, this message translates to:
  /// **'Las invitaciones a distancia no están disponibles en esta versión.'**
  String get joinInviteUnavailable;

  /// Error de red al pedir entrada.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido conectar con el servidor. Comprueba la conexión.'**
  String get joinInviteNetwork;

  /// Error: el paquete cifrado no se pudo abrir.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido abrir la invitación. Pide un enlace nuevo.'**
  String get joinInviteTampered;

  /// Otro error al unirse con un enlace.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido completar la conexión. Inténtalo de nuevo.'**
  String get joinInviteUnknown;

  /// Error: la invitación ya tiene una petición.
  ///
  /// In es, this message translates to:
  /// **'Otra persona ya ha pedido entrar con este enlace. Pide un enlace nuevo.'**
  String get joinInviteTaken;

  /// Resultado cuando la invitación murió.
  ///
  /// In es, this message translates to:
  /// **'La invitación ha caducado o no se ha aceptado.'**
  String get joinInviteGone;

  /// Título mientras se espera la aprobación.
  ///
  /// In es, this message translates to:
  /// **'Esperando a que te acepten'**
  String get joinInviteWaitingTitle;

  /// Texto mientras se espera a que la otra persona vea la petición.
  ///
  /// In es, this message translates to:
  /// **'Quien te invitó tiene que ver tu petición. Cuando su móvil responda, verás aquí un código para comparar. Este móvil espera la confirmación hasta 10 minutos.'**
  String get joinInviteWaitingBody;

  /// Título de la comparación del código.
  ///
  /// In es, this message translates to:
  /// **'Compara el código'**
  String get joinInviteConfirmTitle;

  /// Texto de la comparación del código.
  ///
  /// In es, this message translates to:
  /// **'Pregunta a quien te invitó qué código ve en su móvil. Tiene que ser el mismo que este. Cuando lo confirme en su móvil, entrarás en el grupo.'**
  String get joinInviteConfirmBody;

  /// Botón que cancela porque el código no coincide.
  ///
  /// In es, this message translates to:
  /// **'No coincide, cancelar'**
  String get joinInviteMismatch;

  /// Texto tras cancelar por un código distinto.
  ///
  /// In es, this message translates to:
  /// **'Has cancelado y no has entrado en el grupo. Pide a quien te invitó un enlace nuevo.'**
  String get joinInviteMismatchBody;

  /// Aviso tras entrar con una invitación.
  ///
  /// In es, this message translates to:
  /// **'Ya estás en el grupo de {name}. La lista llegará en unos segundos.'**
  String joinInviteDoneBody(String name);

  /// Botón que vuelve al principio de Unirme con un enlace.
  ///
  /// In es, this message translates to:
  /// **'Volver a empezar'**
  String get joinInviteRestart;

  /// Detalle del error: el servidor rechaza la primera subida por tamaño (máx. 256 KiB).
  ///
  /// In es, this message translates to:
  /// **'La lista es demasiado grande para la primera subida.'**
  String get syncIssueFirstUpload;

  /// Aviso sobre el código en la pantalla de aprobación.
  ///
  /// In es, this message translates to:
  /// **'Compara este código con el que ve la otra persona.'**
  String get inviteCompareNotice;

  /// Línea bajo el código mientras quien invita aún no ha dado acceso.
  ///
  /// In es, this message translates to:
  /// **'Esperando a que confirme en su móvil…'**
  String get joinInviteWaitingForConfirm;

  /// Chip del selector de ocasión de Reparto que enseña los regalos de todas las ocasiones.
  ///
  /// In es, this message translates to:
  /// **'Todas'**
  String get familyChipAll;

  /// Chip del selector de ocasión de Reparto que reúne los cumpleaños de todas las personas.
  ///
  /// In es, this message translates to:
  /// **'Cumpleaños'**
  String get familyChipBirthdays;

  /// Etiqueta accesible del grupo de chips que eligen la ocasión en Reparto.
  ///
  /// In es, this message translates to:
  /// **'Ocasión'**
  String get familyOccasionPickerLabel;

  /// Subtítulo de Reparto cuando se ven los regalos de todas las ocasiones.
  ///
  /// In es, this message translates to:
  /// **'Todas las ocasiones'**
  String get familyForAll;

  /// Subtítulo de Reparto con la ocasión elegida y su fecha: «Para Reyes, 6 de enero».
  ///
  /// In es, this message translates to:
  /// **'Para {name}, {date}'**
  String familyForOccasion(String name, String date);

  /// Subtítulo de Reparto cuando se ven los cumpleaños.
  ///
  /// In es, this message translates to:
  /// **'Para los cumpleaños'**
  String get familyForBirthdays;

  /// Parte de la etiqueta accesible de una celda de Reparto con las ocasiones de sus regalos; {names} es una lista separada por comas como «Tió, Reyes».
  ///
  /// In es, this message translates to:
  /// **'para {names}'**
  String familyCellOccasions(String names);

  /// Etiqueta accesible de los indicadores del carrusel de cuenta atrás de Personas.
  ///
  /// In es, this message translates to:
  /// **'Ocasión {page} de {total}'**
  String peopleCarouselPage(int page, int total);

  /// Etiqueta accesible de los indicadores del carrusel de cuenta atrás de Personas cuando se ven dos tarjetas a la vez (tablet).
  ///
  /// In es, this message translates to:
  /// **'Ocasiones {first} y {last} de {total}'**
  String peopleCarouselRange(int first, int last, int total);

  /// Título de la lista de tipos al crear una ocasión.
  ///
  /// In es, this message translates to:
  /// **'Tipo de ocasión'**
  String get occasionTypeTitle;

  /// Tipo de ocasión: la fecha cambia cada año.
  ///
  /// In es, this message translates to:
  /// **'Año Nuevo Chino'**
  String get occasionKindChineseNewYear;

  /// Tipo de ocasión: regalo de casados.
  ///
  /// In es, this message translates to:
  /// **'Boda'**
  String get occasionKindWedding;

  /// Tipo de ocasión: aniversario de pareja o de boda.
  ///
  /// In es, this message translates to:
  /// **'Aniversario'**
  String get occasionKindAnniversary;

  /// Tipo de ocasión: 23 de abril, libro y rosa.
  ///
  /// In es, this message translates to:
  /// **'Sant Jordi'**
  String get occasionKindSantJordi;

  /// Tipo de ocasión: 14 de febrero.
  ///
  /// In es, this message translates to:
  /// **'San Valentín'**
  String get occasionKindValentine;

  /// Tipo de ocasión: bautizo o nacimiento de un bebé.
  ///
  /// In es, this message translates to:
  /// **'Bautizo o nacimiento'**
  String get occasionKindBaptism;

  /// Tipo de ocasión: primera comunión.
  ///
  /// In es, this message translates to:
  /// **'Comunión'**
  String get occasionKindCommunion;

  /// Tipo de ocasión: graduación o fin de curso.
  ///
  /// In es, this message translates to:
  /// **'Graduación o fin de curso'**
  String get occasionKindGraduation;

  /// Tipo de ocasión libre: con nombre, color e icono a elegir.
  ///
  /// In es, this message translates to:
  /// **'Otra'**
  String get occasionKindCustom;

  /// Aviso bajo la fecha de la ocasión Año Nuevo Chino.
  ///
  /// In es, this message translates to:
  /// **'La fecha cambia cada año y se calcula sola.'**
  String get occasionChineseNewYearHint;

  /// Etiqueta de la fila de colores de una ocasión «Otra».
  ///
  /// In es, this message translates to:
  /// **'Color'**
  String get occasionCustomColor;

  /// Etiqueta de la fila de iconos de una ocasión «Otra».
  ///
  /// In es, this message translates to:
  /// **'Icono'**
  String get occasionCustomIcon;

  /// Nombre del color turquesa de una ocasión «Otra».
  ///
  /// In es, this message translates to:
  /// **'Turquesa'**
  String get occasionColorTeal;

  /// Nombre del color pizarra de una ocasión «Otra».
  ///
  /// In es, this message translates to:
  /// **'Pizarra'**
  String get occasionColorSlate;

  /// Nombre del icono estrella de una ocasión «Otra».
  ///
  /// In es, this message translates to:
  /// **'Estrella'**
  String get occasionIconStar;

  /// Nombre del icono corazón de una ocasión «Otra».
  ///
  /// In es, this message translates to:
  /// **'Corazón'**
  String get occasionIconHeart;

  /// Nombre del icono casa de una ocasión «Otra».
  ///
  /// In es, this message translates to:
  /// **'Casa'**
  String get occasionIconHome;

  /// Nombre del icono viaje de una ocasión «Otra».
  ///
  /// In es, this message translates to:
  /// **'Viaje'**
  String get occasionIconTrip;

  /// Nombre del icono escuela de una ocasión «Otra».
  ///
  /// In es, this message translates to:
  /// **'Escuela'**
  String get occasionIconSchool;

  /// Nombre del icono mascota de una ocasión «Otra».
  ///
  /// In es, this message translates to:
  /// **'Mascota'**
  String get occasionIconPets;

  /// Nombre del icono bebé de una ocasión «Otra».
  ///
  /// In es, this message translates to:
  /// **'Bebé'**
  String get occasionIconBaby;

  /// Nombre del icono trabajo de una ocasión «Otra».
  ///
  /// In es, this message translates to:
  /// **'Trabajo'**
  String get occasionIconWork;

  /// Nombre del icono música de una ocasión «Otra».
  ///
  /// In es, this message translates to:
  /// **'Música'**
  String get occasionIconMusic;

  /// Nombre del icono deporte de una ocasión «Otra».
  ///
  /// In es, this message translates to:
  /// **'Deporte'**
  String get occasionIconSport;

  /// Nombre del icono flor de una ocasión «Otra».
  ///
  /// In es, this message translates to:
  /// **'Flor'**
  String get occasionIconFlower;

  /// Nombre del icono fiesta de una ocasión «Otra».
  ///
  /// In es, this message translates to:
  /// **'Fiesta'**
  String get occasionIconParty;

  /// Título de la sección del carrusel de próximas ocasiones en Personas.
  ///
  /// In es, this message translates to:
  /// **'Próximas ocasiones'**
  String get peopleUpcomingTitle;

  /// Fecha de hoy a la derecha del título del carrusel.
  ///
  /// In es, this message translates to:
  /// **'Hoy, {date}'**
  String todayShort(DateTime date);

  /// Unidad junto al número de la tarjeta del carrusel.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{día} other{días}}'**
  String daysUnit(int count);

  /// Regalos comprados de una ocasión, en la tarjeta del carrusel.
  ///
  /// In es, this message translates to:
  /// **'{done} de {total} {total, plural, one{regalo comprado} other{regalos comprados}}'**
  String occasionGiftsBought(int done, int total);

  /// Grupo de la lista de ocasiones: fiestas y demás fechas que no son cumpleaños.
  ///
  /// In es, this message translates to:
  /// **'Fiestas'**
  String get occasionsGroupCelebrations;

  /// Grupo de la lista de ocasiones: los cumpleaños.
  ///
  /// In es, this message translates to:
  /// **'Cumpleaños'**
  String get occasionsGroupBirthdays;

  /// Fila de totales al pie de la rejilla de Reparto: importe y regalos de cada persona.
  ///
  /// In es, this message translates to:
  /// **'Total estimado'**
  String get familyTotalRow;

  /// Cabecera de la primera columna de la rejilla de Reparto: las personas que reciben.
  ///
  /// In es, this message translates to:
  /// **'Recibe'**
  String get familyRecipientHeader;

  /// Leyenda de la rejilla: celda vacía.
  ///
  /// In es, this message translates to:
  /// **'Nada'**
  String get familyLegendNothing;

  /// Leyenda de la rejilla: hay regalos y falta comprar alguno.
  ///
  /// In es, this message translates to:
  /// **'Por comprar'**
  String get familyLegendToBuy;

  /// Bajo el nombre de una persona: cuántos regalos suyos no tienen quién los regale.
  ///
  /// In es, this message translates to:
  /// **'{count} sin asignar'**
  String familyNoGiverCount(int count);

  /// Título de la hoja de una celda vacía.
  ///
  /// In es, this message translates to:
  /// **'Aún no hay regalos de {giver} para {person}'**
  String repartoSheetNobodyYet(String giver, String person);

  /// Texto de la hoja de una celda vacía cuando la persona tiene regalos sin quién regala.
  ///
  /// In es, this message translates to:
  /// **'Hay regalos sin asignar para {person}. Toca «Sin asignar» en un regalo para elegir quién lo regala.'**
  String repartoSheetUnassignedHint(String person);

  /// Título de la hoja de «Sin asignar» cuando ya no queda ningún regalo sin quién regala en la vista (la ocasión elegida en Reparto).
  ///
  /// In es, this message translates to:
  /// **'Ya no quedan regalos sin asignar para {person} aquí'**
  String repartoSheetAllAssigned(String person);

  /// Texto de la hoja de una celda vacía cuando no hay nada que repartir.
  ///
  /// In es, this message translates to:
  /// **'Apunta un regalo nuevo para empezar.'**
  String get repartoSheetStartHint;

  /// Resumen bajo el título de la hoja de una celda con regalos.
  ///
  /// In es, this message translates to:
  /// **'{gifts} · {price} · toca un nombre para cambiar quién regala'**
  String repartoSheetSummary(String gifts, String price);

  /// Chip de un regalo que aún no tiene quién lo regale.
  ///
  /// In es, this message translates to:
  /// **'Sin asignar'**
  String get repartoSheetWho;

  /// Opción del chip de quién regala para dejar el regalo sin dueño.
  ///
  /// In es, this message translates to:
  /// **'Nadie'**
  String get repartoSheetNobody;

  /// Botón de la hoja de una celda con regalos.
  ///
  /// In es, this message translates to:
  /// **'Añadir regalo'**
  String get repartoSheetAddGift;

  /// Botón de la hoja de una celda vacía.
  ///
  /// In es, this message translates to:
  /// **'Añadir regalo de {giver}'**
  String repartoSheetNewGiftFrom(String giver);

  /// Enlace de la hoja a la lista completa de la persona.
  ///
  /// In es, this message translates to:
  /// **'Ver la lista de {person}'**
  String repartoSheetOpenList(String person);

  /// Título de la hoja con los regalos de una persona que nadie ha asumido.
  ///
  /// In es, this message translates to:
  /// **'Sin asignar'**
  String get repartoSheetNoGiver;

  /// Etiqueta accesible del chip de quién regala en la hoja.
  ///
  /// In es, this message translates to:
  /// **'Quién regala: {giver}. Cambiar'**
  String repartoSheetChipLabel(String giver);

  /// Etiqueta accesible de la hoja de una celda.
  ///
  /// In es, this message translates to:
  /// **'Regalos de {giver} para {person}'**
  String repartoSheetLabel(String giver, String person);

  /// Pista bajo el teclado de bloqueo cuando la huella o el rostro están activados.
  ///
  /// In es, this message translates to:
  /// **'Toca el botón de la huella para desbloquear'**
  String get lockBiometricHint;

  /// Etiqueta accesible del conmutador de las dos vistas de Reparto.
  ///
  /// In es, this message translates to:
  /// **'Vista de Reparto'**
  String get repartoViewLabel;

  /// Botón del conmutador: la vista de rejilla.
  ///
  /// In es, this message translates to:
  /// **'Rejilla'**
  String get repartoViewGrid;

  /// Botón del conmutador: la vista por ocasión. También es el subtítulo de Reparto en esa vista.
  ///
  /// In es, this message translates to:
  /// **'Por ocasión'**
  String get repartoViewOccasion;

  /// Título de las casillas con el número de regalos de cada persona en una ocasión.
  ///
  /// In es, this message translates to:
  /// **'Cuántos paquetes abre cada uno'**
  String get repartoOccasionPackets;

  /// En la franja de una ocasión, bajo las cuentas: los regalos de la celebración anterior que siguen en la lista.
  ///
  /// In es, this message translates to:
  /// **'{count} de {year}'**
  String repartoOccasionFromYear(int count, String year);

  /// No description provided for @repartoOccasionFromEarlier.
  ///
  /// In es, this message translates to:
  /// **'{count} de años anteriores'**
  String repartoOccasionFromEarlier(int count);

  /// En vez de «Sin regalos», cuando a una persona solo le quedan ideas de otro año.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{{count} idea anterior} other{{count} ideas de años anteriores}}'**
  String personOldIdeasCount(int count);

  /// Fila de Personas: lo que no es idea está comprado y quedan ideas.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{todo comprado · {count} idea} other{todo comprado · {count} ideas}}'**
  String personAllBoughtIdeas(int count);

  /// En la franja de una ocasión: cuántos regalos faltan por comprar.
  ///
  /// In es, this message translates to:
  /// **'{count} por comprar'**
  String repartoOccasionToBuy(int count);

  /// En la tarjeta de una persona sin regalos en la ocasión que se ve.
  ///
  /// In es, this message translates to:
  /// **'Nada en {occasion}'**
  String repartoOccasionNothingIn(String occasion);

  /// Chip para añadir el primer regalo de una persona en la ocasión.
  ///
  /// In es, this message translates to:
  /// **'Añadir'**
  String get repartoOccasionAddShort;

  /// Título de una ocasión sin ningún regalo.
  ///
  /// In es, this message translates to:
  /// **'Nada todavía en {occasion}'**
  String repartoOccasionEmptyTitle(String occasion);

  /// Frase de una ocasión sin regalos.
  ///
  /// In es, this message translates to:
  /// **'Cuando apuntes un regalo para este día, aquí verás quién lo trae y cuántos paquetes abre cada uno.'**
  String get repartoOccasionEmptyMessage;

  /// Nombre de la hoja de una persona de Reparto, para el lector de pantalla.
  ///
  /// In es, this message translates to:
  /// **'Ficha de {person}'**
  String repartoPersonSheetLabel(String person);

  /// Etiqueta del nombre de una persona en Reparto: abre su ficha.
  ///
  /// In es, this message translates to:
  /// **'Abrir la ficha de {person}'**
  String repartoPersonOpen(String person);

  /// Etiqueta junto al nombre de la persona dueña de este móvil en Reparto (rejilla, lista por ocasión y su ficha).
  ///
  /// In es, this message translates to:
  /// **'Yo'**
  String get repartoSelfTag;

  /// Nombre de la persona dueña de este móvil para el lector de pantalla; va dentro de «Abrir la ficha de…».
  ///
  /// In es, this message translates to:
  /// **'{name} (yo)'**
  String repartoSelfName(String name);

  /// Frase bajo el nombre en la ficha de una persona de Reparto.
  ///
  /// In es, this message translates to:
  /// **'Cómo sale en Reparto. No se elimina ningún regalo.'**
  String get repartoPersonSheetSub;

  /// Casilla de la ficha: la persona sale (o no) en Reparto.
  ///
  /// In es, this message translates to:
  /// **'Sale en el reparto'**
  String get repartoPersonInReparto;

  /// Explicación de la casilla «Sale en el reparto».
  ///
  /// In es, this message translates to:
  /// **'Si lo quitas, pasa a «Fuera del reparto».'**
  String get repartoPersonInRepartoHint;

  /// Título de la lista de ocasiones de la ficha: una casilla por ocasión.
  ///
  /// In es, this message translates to:
  /// **'Le regaláis en'**
  String get repartoPersonOccasions;

  /// Bloque plegable al final de la rejilla con las personas que no salen en Reparto.
  ///
  /// In es, this message translates to:
  /// **'Fuera del reparto · {count}'**
  String familyOutsideTitle(int count);

  /// Bajo el nombre de una persona del bloque «Fuera del reparto».
  ///
  /// In es, this message translates to:
  /// **'No sale en el reparto'**
  String get familyOutsideNote;

  /// Botón que devuelve una persona al reparto.
  ///
  /// In es, this message translates to:
  /// **'Volver a incluir'**
  String get familyIncludeAgain;

  /// Franja gris de la fila de una persona a la que no se le regala en la ocasión que se ve.
  ///
  /// In es, this message translates to:
  /// **'No le regaláis en {occasion}'**
  String familyExcludedStrip(String occasion);

  /// Franja gris de la fila de una persona sin cumpleaños apuntado, con «Cumpleaños».
  ///
  /// In es, this message translates to:
  /// **'Sin cumpleaños apuntado'**
  String get familyNoBirthdayStrip;

  /// Bajo el nombre de una persona en «Todas»: las ocasiones en las que no se le regala.
  ///
  /// In es, this message translates to:
  /// **'Sin {occasions}'**
  String familySkipsLabel(String occasions);

  /// Leyenda de la rejilla: franja gris, no se le regala en esa ocasión.
  ///
  /// In es, this message translates to:
  /// **'No le regaláis'**
  String get familyLegendExcluded;

  /// Grupo de la vista por ocasión con las personas a las que no se les regala en ella.
  ///
  /// In es, this message translates to:
  /// **'No les regaláis en {occasion}'**
  String repartoOccasionNotGiving(String occasion);

  /// Botón que elimina para siempre una persona, quien regala o una ocasión, tras confirmar.
  ///
  /// In es, this message translates to:
  /// **'Eliminar'**
  String get actionEliminate;

  /// Etiqueta accesible del botón de eliminar.
  ///
  /// In es, this message translates to:
  /// **'Eliminar {name}'**
  String manageDeleteLabel(String name);

  /// Línea bajo el nombre en Ajustes › Personas: explica por qué Archivar y Eliminar están desactivados para la persona elegida en «Este móvil es de».
  ///
  /// In es, this message translates to:
  /// **'Es la persona de este móvil.'**
  String get manageLockedThisDevice;

  /// Línea bajo el nombre en Ajustes › Personas: explica por qué Archivar y Eliminar están desactivados para la persona dueña de otro dispositivo conectado de la familia.
  ///
  /// In es, this message translates to:
  /// **'Esta persona tiene otro dispositivo conectado al grupo.'**
  String get manageLockedOtherDevice;

  /// Título del diálogo que pregunta antes de eliminar a una persona o a quien regala.
  ///
  /// In es, this message translates to:
  /// **'¿Eliminar a {name}?'**
  String deletePersonTitle(String name);

  /// Título del diálogo que pregunta antes de eliminar una ocasión.
  ///
  /// In es, this message translates to:
  /// **'¿Eliminar «{name}»?'**
  String deleteOccasionTitle(String name);

  /// Consecuencia de eliminar a una persona: sus regalos se eliminan con ella. Vacío si no tiene.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, =0{} one{También se eliminará el regalo que hay para esta persona.} other{También se eliminarán los {count} regalos que hay para esta persona.}}'**
  String deletePersonGifts(int count);

  /// Número de deseos visibles que se eliminan al borrar a una persona
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{También se eliminará 1 deseo de esta persona.} other{También se eliminarán {count} deseos de esta persona.}}'**
  String deletePersonWishes(int count);

  /// Consecuencia de eliminar a una persona que tiene ocasión de cumpleaños.
  ///
  /// In es, this message translates to:
  /// **'Su cumpleaños también se eliminará de la lista de ocasiones.'**
  String get deleteBirthdayToo;

  /// Consecuencia de eliminar a quien regala: sus regalos no se eliminan. Vacío si no tiene.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, =0{} one{Su regalo seguirá en la lista sin nadie asignado en «Quién regala».} other{Sus {count} regalos seguirán en la lista sin nadie asignado en «Quién regala».}}'**
  String deleteGiverGifts(int count);

  /// Consecuencia de eliminar una ocasión: sus regalos no se eliminan. Vacío si no tiene.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, =0{} one{Su regalo se quedará sin ocasión.} other{Sus {count} regalos se quedarán sin ocasión.}}'**
  String deleteOccasionGifts(int count);

  /// Final de los avisos de borrado cuando el cambio no llega a otros móviles.
  ///
  /// In es, this message translates to:
  /// **'No se puede deshacer.'**
  String get deleteCannotUndo;

  /// Aviso final de todo diálogo de eliminar.
  ///
  /// In es, this message translates to:
  /// **'No se puede deshacer. Se elimina también en los móviles de tu grupo.'**
  String get deleteIrreversible;

  /// Consecuencia de eliminar a una persona que había pedido regalos para otras.
  ///
  /// In es, this message translates to:
  /// **'Su nombre dejará de aparecer en los regalos que pidió para otras personas.'**
  String get deleteRequestedByToo;

  /// Consecuencia de eliminar a quien regala si contaba como gasto de casa y tenía regalos.
  ///
  /// In es, this message translates to:
  /// **'Sus importes dejan de contar en el presupuesto de la casa.'**
  String get deleteGiverBudget;

  /// Aviso cuando falla el guardado al eliminar.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido eliminar. Inténtalo de nuevo.'**
  String get deleteError;

  /// Aviso cuando eliminar una persona, quien regala o una ocasión se rechaza porque algún móvil de la familia aún no entiende los planes de deseos.
  ///
  /// In es, this message translates to:
  /// **'Para eliminar esto, todos los móviles del grupo necesitan la última versión.'**
  String get deleteDevicesNeedUpdate;

  /// Aviso del editor de regalos cuando el regalo o su persona se eliminaron en otro móvil.
  ///
  /// In es, this message translates to:
  /// **'No se ha guardado: este regalo ya no está disponible en este móvil.'**
  String get giftNotSaved;

  /// Aviso tras eliminar un regalo, con la acción Deshacer.
  ///
  /// In es, this message translates to:
  /// **'Se ha eliminado el regalo «{name}»'**
  String giftDeletedNotice(String name);

  /// Aviso con Deshacer mientras el regalo sigue visible antes de confirmar el borrado en móvil.
  ///
  /// In es, this message translates to:
  /// **'Se eliminará «{name}»'**
  String giftDeletePendingNotice(String name);

  /// Aviso cuando ya no se puede cancelar un borrado de regalo.
  ///
  /// In es, this message translates to:
  /// **'Ya no se puede deshacer la eliminación.'**
  String get giftUndoUnavailable;

  /// Primer grupo de Ajustes: personas, quién regala, ocasiones y archivo.
  ///
  /// In es, this message translates to:
  /// **'Grupo'**
  String get settingsSectionFamily;

  /// Grupo de Ajustes con lo que solo afecta a este móvil: de quién es, bloqueo, idioma y apariencia.
  ///
  /// In es, this message translates to:
  /// **'Este móvil'**
  String get settingsSectionDevice;

  /// Primera fila del grupo Este móvil en Ajustes; a su derecha va el nombre de la persona dueña de este móvil, o Sin elegir.
  ///
  /// In es, this message translates to:
  /// **'Este móvil es de'**
  String get settingsSelf;

  /// Valor de la fila Este móvil es de cuando no se ha elegido a nadie, y última opción de su hoja.
  ///
  /// In es, this message translates to:
  /// **'Sin elegir'**
  String get settingsSelfNobody;

  /// Título de la hoja donde se elige la persona dueña de este móvil.
  ///
  /// In es, this message translates to:
  /// **'¿De quién es este móvil?'**
  String get settingsSelfSheetTitle;

  /// Frase bajo el título de la hoja ¿De quién es este móvil?: la elección se queda en este móvil.
  ///
  /// In es, this message translates to:
  /// **'Solo vale en este móvil; no se comparte.'**
  String get settingsSelfSheetHint;

  /// Aviso cuando falla el guardado al elegir de quién es este móvil.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido guardar. Inténtalo de nuevo.'**
  String get settingsSelfError;

  /// Grupo de Ajustes con los móviles de la familia y la copia de seguridad.
  ///
  /// In es, this message translates to:
  /// **'Compartir y copia'**
  String get settingsSectionShare;

  /// Último grupo de Ajustes: acerca de la app.
  ///
  /// In es, this message translates to:
  /// **'Acerca de'**
  String get settingsSectionAbout;

  /// Fila de Ajustes y título de la pantalla que reúne lo archivado.
  ///
  /// In es, this message translates to:
  /// **'Archivo'**
  String get settingsArchive;

  /// Fila de Ajustes y título de la pantalla del fichero .gifthuddle.
  ///
  /// In es, this message translates to:
  /// **'Copia para otro móvil'**
  String get settingsBackup;

  /// Fila de Ajustes que abre Acerca de; a su derecha va el número de versión.
  ///
  /// In es, this message translates to:
  /// **'Acerca de Gift Huddle'**
  String get settingsAboutApp;

  /// Última fila de Ajustes, en rojo, y botón final de su confirmación: borra todos los datos de este móvil.
  ///
  /// In es, this message translates to:
  /// **'Borrar todo'**
  String get eraseAllTitle;

  /// Frase bajo la fila Borrar todo de Ajustes.
  ///
  /// In es, this message translates to:
  /// **'El grupo, el PIN y los ajustes de este móvil.'**
  String get eraseAllHint;

  /// Como eraseAllHint, con varios grupos.
  ///
  /// In es, this message translates to:
  /// **'Los grupos, el PIN y los ajustes de este móvil.'**
  String get eraseAllHintGroups;

  /// Título del primer diálogo de Borrar todo.
  ///
  /// In es, this message translates to:
  /// **'¿Borrar todo?'**
  String get eraseAllConfirmTitle;

  /// Texto del primer diálogo de Borrar todo: qué se borra, que no se puede deshacer y que los demás móviles no cambian.
  ///
  /// In es, this message translates to:
  /// **'Se borran de este móvil el grupo entero, el PIN y los ajustes, y la app vuelve a empezar de cero. No se puede deshacer. Los demás móviles de tu grupo conservan su copia.'**
  String get eraseAllConfirmBody;

  /// Frase del primer diálogo de «Borrar todo», solo si este móvil tiene un código de recuperación activo.
  ///
  /// In es, this message translates to:
  /// **'El código de recuperación creado en este móvil dejará de valer cuando el servidor confirme la baja. Hasta entonces podría seguir dando acceso a la lista.'**
  String get eraseAllConfirmRecovery;

  /// Frase que se añade al primer diálogo de Borrar todo cuando la app puede sincronizar: este móvil desconecta antes las webs que conectó (ADR 0012; las de otros móviles siguen) y sale de la familia; si no queda nadie más conectado, se borra la copia cifrada.
  ///
  /// In es, this message translates to:
  /// **'Antes, este móvil intentará desconectar los navegadores que conectaste con él y salir del grupo. Si no queda nadie más conectado, también se borra la copia cifrada. Si no se puede confirmar, los datos de este móvil se borran igualmente.'**
  String get eraseAllConfirmServer;

  /// Botón del primer diálogo de Borrar todo: lleva al último paso.
  ///
  /// In es, this message translates to:
  /// **'Continuar'**
  String get eraseAllContinue;

  /// Título del segundo diálogo de Borrar todo, donde se escribe una palabra para confirmar.
  ///
  /// In es, this message translates to:
  /// **'Último paso'**
  String get eraseAllTypeTitle;

  /// Texto del segundo diálogo de Borrar todo; word es la palabra de eraseAllWord.
  ///
  /// In es, this message translates to:
  /// **'Escribe {word} para confirmar que quieres borrarlo todo.'**
  String eraseAllTypeBody(String word);

  /// Palabra que hay que escribir para confirmar Borrar todo. Se compara sin distinguir mayúsculas.
  ///
  /// In es, this message translates to:
  /// **'BORRAR'**
  String get eraseAllWord;

  /// Etiqueta del campo donde se escribe la palabra que confirma Borrar todo.
  ///
  /// In es, this message translates to:
  /// **'Confirmación'**
  String get eraseAllFieldLabel;

  /// Estado del diálogo de Borrar todo mientras se borra la copia cifrada para sincronizar.
  ///
  /// In es, this message translates to:
  /// **'Borrando…'**
  String get eraseAllWorking;

  /// Espera de «Borrar todo» con varios grupos en el móvil.
  ///
  /// In es, this message translates to:
  /// **'Saliendo de tus grupos antes de borrar. Puede tardar unos segundos.'**
  String get eraseAllLeavingGroups;

  /// Tras «Borrar todo» con varios grupos, si el servidor no confirmó alguna salida.
  ///
  /// In es, this message translates to:
  /// **'Este móvil podría seguir apareciendo en «Móviles del grupo» de alguno de tus grupos, y sus códigos de recuperación, si los creaste, podrían seguir funcionando. Puedes quitarlo desde otro móvil de ese grupo.'**
  String get eraseAllStillListedGroups;

  /// Como eraseAllWebStillOpenBody, con varios grupos.
  ///
  /// In es, this message translates to:
  /// **'Una web que conectaste con este móvil podría seguir viendo la lista de alguno de tus grupos, y sus códigos de recuperación, si los creaste, podrían seguir funcionando.\n\nEn otro móvil de ese grupo, quita este móvil en «Móviles del grupo». Después, en ese navegador, abre Ajustes y elige «Olvidar este ordenador».'**
  String get eraseAllWebStillOpenGroups;

  /// Como eraseAllConfirmRecovery, con varios grupos.
  ///
  /// In es, this message translates to:
  /// **'Los códigos de recuperación creados en este móvil dejarán de valer cuando el servidor confirme la baja. Hasta entonces podrían seguir dando acceso a las listas.'**
  String get eraseAllConfirmRecoveryGroups;

  /// Aviso cuando falla el borrado de los datos de este móvil.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido borrar todo. Inténtalo de nuevo.'**
  String get eraseAllFailed;

  /// Explicación de la pantalla que pide el PIN entre el primer diálogo de Borrar todo y el último paso.
  ///
  /// In es, this message translates to:
  /// **'Escribe tu PIN para continuar.'**
  String get eraseAllPinPrompt;

  /// Motivo que enseña el sistema al pedir la huella o el rostro antes del último paso de Borrar todo.
  ///
  /// In es, this message translates to:
  /// **'Confirma que quieres borrar todo'**
  String get eraseAllBiometricReason;

  /// Valor de la fila Bloqueo cuando no hay PIN.
  ///
  /// In es, this message translates to:
  /// **'Sin bloqueo'**
  String get settingsLockOff;

  /// Valor de la fila Bloqueo cuando hay PIN sin huella ni rostro.
  ///
  /// In es, this message translates to:
  /// **'PIN'**
  String get settingsLockPin;

  /// Valor de la fila Bloqueo cuando hay PIN y huella o rostro.
  ///
  /// In es, this message translates to:
  /// **'PIN y biometría'**
  String get settingsLockPinBiometrics;

  /// Valor de la fila Apariencia: el color y el tema elegidos.
  ///
  /// In es, this message translates to:
  /// **'{accent} · {theme}'**
  String settingsAppearanceValue(String accent, String theme);

  /// Frase bajo la opción Sistema de la hoja de idioma: el idioma que usa el móvil.
  ///
  /// In es, this message translates to:
  /// **'Ahora: {language}'**
  String settingsLanguageSystemNow(String language);

  /// Valor de la fila Móviles de la familia cuando no hay otro móvil conectado.
  ///
  /// In es, this message translates to:
  /// **'Solo este'**
  String get settingsDevicesOnlyThis;

  /// Valor de la fila Móviles de la familia: cuántos hay y el estado en una o dos palabras.
  ///
  /// In es, this message translates to:
  /// **'{count} · {status}'**
  String settingsDevicesValue(int count, String status);

  /// Estado de la sincronización en minúsculas, tras el número de móviles.
  ///
  /// In es, this message translates to:
  /// **'al día'**
  String get syncShortUpToDate;

  /// Estado de la sincronización en minúsculas, tras el número de móviles.
  ///
  /// In es, this message translates to:
  /// **'sincronizando'**
  String get syncShortSyncing;

  /// Estado de la sincronización en minúsculas, tras el número de móviles.
  ///
  /// In es, this message translates to:
  /// **'pendiente'**
  String get syncShortPending;

  /// Estado de la sincronización en minúsculas, tras el número de móviles.
  ///
  /// In es, this message translates to:
  /// **'sin conectar'**
  String get syncShortOffline;

  /// Estado de la sincronización en minúsculas, tras el número de móviles.
  ///
  /// In es, this message translates to:
  /// **'con error'**
  String get syncShortError;

  /// Estado de la sincronización en minúsculas, tras el número de móviles.
  ///
  /// In es, this message translates to:
  /// **'apagada'**
  String get syncShortOff;

  /// Subtítulo de la pantalla Archivo.
  ///
  /// In es, this message translates to:
  /// **'Lo que archivas deja de aparecer en las listas, pero conserva sus regalos.'**
  String get archiveSubtitle;

  /// Subtítulo de la pantalla Archivo cuando está vacía.
  ///
  /// In es, this message translates to:
  /// **'No hay nada archivado.'**
  String get archiveEmpty;

  /// Nota al pie de la pantalla Archivo.
  ///
  /// In es, this message translates to:
  /// **'Archivar no borra nada. Eliminar sí, y para siempre.'**
  String get archiveNote;

  /// Título de la tarjeta de estado cuando no hay otro móvil conectado.
  ///
  /// In es, this message translates to:
  /// **'Solo en este móvil'**
  String get devicesSoloTitle;

  /// Frase de la tarjeta de estado cuando no hay otro móvil conectado.
  ///
  /// In es, this message translates to:
  /// **'Conecta otro para ver el mismo grupo en los dos.'**
  String get devicesSoloBody;

  /// Título de la tarjeta de estado mientras otro móvil espera la aprobación o termina de conectarse.
  ///
  /// In es, this message translates to:
  /// **'Conectando otro móvil'**
  String get devicesPendingTitle;

  /// Frase de la tarjeta de estado mientras otro móvil termina de conectarse.
  ///
  /// In es, this message translates to:
  /// **'Esperando a que el otro móvil termine de conectarse.'**
  String get devicesPendingBody;

  /// Solo fuera de la versión de tienda: botón de Conectar la web que pega el texto del QR (pruebas sin cámara).
  ///
  /// In es, this message translates to:
  /// **'Pegar el código del QR'**
  String get connectWebPasteCode;

  /// Nota bajo la persona de este móvil en la lista de elegir persona.
  ///
  /// In es, this message translates to:
  /// **'Este móvil'**
  String get personPickerThisPhone;

  /// Título de la tarjeta de estado cuando no hay otro móvil conectado pero hay un código de recuperación activo: la lista tiene una copia cifrada para sincronizar.
  ///
  /// In es, this message translates to:
  /// **'Copia de recuperación guardada'**
  String get devicesRecoveryTitle;

  /// Frase de la tarjeta de estado con un código de recuperación activo y ningún otro móvil conectado.
  ///
  /// In es, this message translates to:
  /// **'Con tu código puedes recuperar la lista a partir de la copia cifrada para sincronizar. Conecta otro móvil para ver la lista en los dos.'**
  String get devicesRecoveryBody;

  /// Título de la tarjeta de estado con dos móviles conectados en una versión sin servidor de sincronización.
  ///
  /// In es, this message translates to:
  /// **'Conectados por fichero o QR'**
  String get devicesManualTitle;

  /// Frase de la tarjeta de estado con dos móviles conectados en una versión sin servidor; debajo está la fila Enviar la lista ahora.
  ///
  /// In es, this message translates to:
  /// **'Sin sincronización automática: envía la lista cuando cambie.'**
  String get devicesManualBody;

  /// Título de la tarjeta de estado con la sincronización al día.
  ///
  /// In es, this message translates to:
  /// **'Todo al día'**
  String get devicesUpToDateTitle;

  /// Frase de la tarjeta de estado al día; status es «Sincronizado hace 1 min».
  ///
  /// In es, this message translates to:
  /// **'{status}. Cifrado de extremo a extremo.'**
  String devicesUpToDateBody(String status);

  /// Frase de la tarjeta de estado antes de la primera sincronización.
  ///
  /// In es, this message translates to:
  /// **'Cifrado de extremo a extremo.'**
  String get devicesEncrypted;

  /// Título de la tarjeta de estado tras «Dejar de sincronizar».
  ///
  /// In es, this message translates to:
  /// **'Sincronización apagada'**
  String get devicesOffTitle;

  /// Frase de la tarjeta de estado con la sincronización apagada.
  ///
  /// In es, this message translates to:
  /// **'Los cambios no salen de este móvil.'**
  String get devicesOffBody;

  /// Botón de la tarjeta de estado que vuelve a encender la sincronización.
  ///
  /// In es, this message translates to:
  /// **'Encender'**
  String get devicesTurnOn;

  /// Aviso tras encender la sincronización.
  ///
  /// In es, this message translates to:
  /// **'Sincronización encendida.'**
  String get syncTurnedOn;

  /// Título de la tarjeta de estado sin red.
  ///
  /// In es, this message translates to:
  /// **'No se puede conectar'**
  String get devicesOfflineTitle;

  /// Frase de la tarjeta de estado sin red.
  ///
  /// In es, this message translates to:
  /// **'Los cambios se enviarán luego.'**
  String get devicesOfflineBody;

  /// Frase de la tarjeta de estado tras tres intentos seguidos sin poder conectar con ninguna ruta del servidor (1.0.6).
  ///
  /// In es, this message translates to:
  /// **'Si tienes internet, puede que tu operador esté bloqueando el servicio. Prueba con datos móviles u otra wifi.'**
  String get syncBlockedHint;

  /// Título de la ayuda de conexión (hoja) y fila de Ajustes que la abre (ADR 0014, D).
  ///
  /// In es, this message translates to:
  /// **'Si no se puede conectar'**
  String get connectionHelpTitle;

  /// Botón bajo el aviso de que no se puede conectar: abre o despliega la ayuda de conexión.
  ///
  /// In es, this message translates to:
  /// **'Qué puedo hacer'**
  String get connectionHelpAction;

  /// Frase bajo el título de la ayuda de conexión. No nombra a nadie ni asegura que sea un bloqueo.
  ///
  /// In es, this message translates to:
  /// **'Si internet funciona y esto no, puede ser tu operador: algunos bloquean a ratos servicios como este.'**
  String get connectionHelpIntro;

  /// Ayuda de conexión: lo primero que se dice.
  ///
  /// In es, this message translates to:
  /// **'Tus cambios están guardados'**
  String get connectionHelpSavedTitle;

  /// Ayuda de conexión, en la app del móvil.
  ///
  /// In es, this message translates to:
  /// **'Siguen en este móvil y se enviarán solos en cuanto la app vuelva a conectar.'**
  String get connectionHelpSavedBody;

  /// Ayuda de conexión, en la versión web.
  ///
  /// In es, this message translates to:
  /// **'Lo que hayas cambiado sigue en este navegador y se enviará solo en cuanto la web vuelva a conectar.'**
  String get connectionHelpSavedBodyWeb;

  /// Ayuda de conexión: primer paso.
  ///
  /// In es, this message translates to:
  /// **'Prueba con otra red'**
  String get connectionHelpNetworkTitle;

  /// Ayuda de conexión, en la app del móvil.
  ///
  /// In es, this message translates to:
  /// **'Datos móviles u otra wifi. Mejor si es de otro operador.'**
  String get connectionHelpNetworkBody;

  /// Ayuda de conexión, en la versión web.
  ///
  /// In es, this message translates to:
  /// **'Comparte los datos de tu móvil con este ordenador, o usa otra wifi.'**
  String get connectionHelpNetworkBodyWeb;

  /// Ayuda de conexión, en la app del móvil: para quien usa la web.
  ///
  /// In es, this message translates to:
  /// **'Si te pasa en el ordenador'**
  String get connectionHelpComputerTitle;

  /// Ayuda de conexión, en la app del móvil. «Él» es el ordenador.
  ///
  /// In es, this message translates to:
  /// **'Comparte con él los datos de tu móvil.'**
  String get connectionHelpComputerBody;

  /// Ayuda de conexión: qué no hacer.
  ///
  /// In es, this message translates to:
  /// **'No borres nada'**
  String get connectionHelpKeepTitle;

  /// Ayuda de conexión, en la app del móvil.
  ///
  /// In es, this message translates to:
  /// **'No hace falta volver a conectar los móviles. En el ordenador, no borres los datos del navegador.'**
  String get connectionHelpKeepBody;

  /// Ayuda de conexión, en la versión web.
  ///
  /// In es, this message translates to:
  /// **'Si borras los datos del navegador o vuelves a conectar este ordenador, se pierde lo que aún no se ha enviado.'**
  String get connectionHelpKeepBodyWeb;

  /// Ayuda de conexión, en la app del móvil.
  ///
  /// In es, this message translates to:
  /// **'Si un enlace de invitación no abre'**
  String get connectionHelpInviteTitle;

  /// Ayuda de conexión. Los huecos son los nombres exactos de los botones de la app.
  ///
  /// In es, this message translates to:
  /// **'Copia el enlace. Si ya tienes un grupo, ve a {share} › {more} › {other} › {paste}. Si acabas de instalar la app, elige {first} › {join}.'**
  String connectionHelpInviteBody(
    String share,
    String more,
    String other,
    String paste,
    String first,
    String join,
  );

  /// Ayuda de conexión: al final, sin garantía.
  ///
  /// In es, this message translates to:
  /// **'Como último recurso, cambiar el DNS o usar una VPN de confianza puede ayudar. No hay garantía.'**
  String get connectionHelpLastResort;

  /// Cabecera de la lista de móviles de la familia; a su derecha va cuántos hay.
  ///
  /// In es, this message translates to:
  /// **'Conectados'**
  String get devicesConnected;

  /// Nombre o frase del móvil propio en la lista de conectados.
  ///
  /// In es, this message translates to:
  /// **'Este móvil'**
  String get devicesThisPhone;

  /// Nombre del móvil conectado cuando no se sabe cómo se llama.
  ///
  /// In es, this message translates to:
  /// **'Otro móvil'**
  String get devicesOtherPhone;

  /// Frase bajo el nombre del otro móvil en la lista de conectados.
  ///
  /// In es, this message translates to:
  /// **'Conectado a este grupo'**
  String get devicesPeerHint;

  /// Frase bajo un móvil conectado que se unió con «Elegir después» y todavía no tiene persona.
  ///
  /// In es, this message translates to:
  /// **'Sin persona: aún no ve las sorpresas'**
  String get devicesPeerNoPerson;

  /// Línea discreta bajo la lista de móviles de la familia cuando no se ha podido leer el registro de móviles.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido leer la lista de móviles.'**
  String get devicesListError;

  /// Botón principal de Móviles de la familia y título de su hoja.
  ///
  /// In es, this message translates to:
  /// **'Conectar otro móvil'**
  String get devicesConnect;

  /// Pregunta de la hoja Conectar otro móvil.
  ///
  /// In es, this message translates to:
  /// **'¿Dónde está el otro móvil?'**
  String get devicesConnectQuestion;

  /// Opción de la hoja Conectar otro móvil: se enseña un QR en persona.
  ///
  /// In es, this message translates to:
  /// **'Está aquí'**
  String get devicesHereTitle;

  /// Frase de la opción Está aquí.
  ///
  /// In es, this message translates to:
  /// **'Enséñale un código QR. Es lo más rápido.'**
  String get devicesHereHint;

  /// Opción de la hoja Conectar otro móvil: se envía un enlace de invitación.
  ///
  /// In es, this message translates to:
  /// **'Está lejos'**
  String get devicesFarTitle;

  /// Frase de la opción Está lejos.
  ///
  /// In es, this message translates to:
  /// **'Envíale un enlace y comprobad juntos el código.'**
  String get devicesFarHint;

  /// Fila de Móviles de la familia en una versión sin servidor: envía el fichero .gifthuddle al otro móvil.
  ///
  /// In es, this message translates to:
  /// **'Enviar la lista ahora'**
  String get devicesSendNow;

  /// Frase de la fila Enviar la lista ahora.
  ///
  /// In es, this message translates to:
  /// **'Con un fichero .gifthuddle, por donde quieras.'**
  String get devicesSendNowHint;

  /// Fila de Móviles de la familia y título de su hoja.
  ///
  /// In es, this message translates to:
  /// **'Más opciones'**
  String get devicesMore;

  /// Frase de la fila Más opciones.
  ///
  /// In es, this message translates to:
  /// **'Unirme a otro grupo, dejar de sincronizar'**
  String get devicesMoreHint;

  /// Fila de Más opciones y título de su paso.
  ///
  /// In es, this message translates to:
  /// **'Unirme a otro grupo'**
  String get devicesJoinOther;

  /// Frase de la fila Unir este móvil a otra familia.
  ///
  /// In es, this message translates to:
  /// **'Se añade aparte de los que ya tienes.'**
  String get devicesJoinOtherHint;

  /// Opción para unirse a otra familia leyendo el QR del otro móvil.
  ///
  /// In es, this message translates to:
  /// **'Escanear su QR'**
  String get devicesScanTitle;

  /// Frase de la opción Escanear su QR.
  ///
  /// In es, this message translates to:
  /// **'El otro móvil lo enseña en «Conectar otro móvil».'**
  String get devicesScanHint;

  /// Opción para unirse a otra familia con un enlace.
  ///
  /// In es, this message translates to:
  /// **'Pegar un enlace de invitación'**
  String get devicesPasteLinkTitle;

  /// Frase de la opción Pegar un enlace de invitación.
  ///
  /// In es, this message translates to:
  /// **'Si te lo enviaron por mensaje.'**
  String get devicesPasteLinkHint;

  /// Fila de Más opciones y título del paso con la nota de privacidad.
  ///
  /// In es, this message translates to:
  /// **'Cómo se protege la lista'**
  String get devicesPrivacyTitle;

  /// Botón que cierra una explicación.
  ///
  /// In es, this message translates to:
  /// **'Entendido'**
  String get actionUnderstood;

  /// Subtítulo de la pantalla Copia de seguridad.
  ///
  /// In es, this message translates to:
  /// **'Pasa la lista a un móvil que ya está en el grupo. No sirve para recuperarla si pierdes este móvil.'**
  String get backupSubtitle;

  /// Fila de Copia de seguridad: abre la hoja de compartir con el fichero.
  ///
  /// In es, this message translates to:
  /// **'Guardar una copia'**
  String get backupSaveTitle;

  /// Frase de la fila Guardar una copia.
  ///
  /// In es, this message translates to:
  /// **'Un fichero .gifthuddle cifrado, sin regalos en secreto ni planes de compra.'**
  String get backupSaveHint;

  /// Fila de Copia de seguridad y título de su hoja.
  ///
  /// In es, this message translates to:
  /// **'Abrir una copia'**
  String get backupRestoreTitle;

  /// Frase de la fila Recuperar una copia.
  ///
  /// In es, this message translates to:
  /// **'Desde un fichero o desde el portapapeles.'**
  String get backupRestoreHint;

  /// Subtítulo de la hoja Recuperar una copia.
  ///
  /// In es, this message translates to:
  /// **'La copia se combina con tu lista: queda el cambio más reciente y también se aplican los borrados.'**
  String get backupRestoreSubtitle;

  /// Opción de la hoja Recuperar una copia.
  ///
  /// In es, this message translates to:
  /// **'Pegar desde el portapapeles'**
  String get backupPasteTitle;

  /// Frase de la opción Pegar desde el portapapeles.
  ///
  /// In es, this message translates to:
  /// **'Si te llegó como enlace o como texto.'**
  String get backupPasteHint;

  /// Nota de la hoja Recuperar una copia: cómo se abre un fichero.
  ///
  /// In es, this message translates to:
  /// **'Para abrir un fichero .gifthuddle, tócalo en Archivos o en el mensaje donde te llegó y elige Gift Huddle.'**
  String get backupFileNote;

  /// Nota al pie de la pantalla Copia de seguridad.
  ///
  /// In es, this message translates to:
  /// **'La copia está cifrada con la clave del grupo. Solo puedes abrirla en un móvil que ya forme parte de ese grupo.'**
  String get backupNote;

  /// Aviso: copias que llegaron y no se pudieron recibir.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{Vuelve a abrir la copia} other{Vuelve a abrir las copias}}'**
  String incomingRejectedTitle(int count);

  /// Qué hacer con las copias que no se recibieron.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{No se ha podido recibir una copia. Ábrela otra vez desde donde te llegó.} other{No se han podido recibir {count} copias. Ábrelas otra vez desde donde te llegaron.}}'**
  String incomingRejectedBody(int count);

  /// Frase de la fila Código de recuperación en la pantalla de la copia.
  ///
  /// In es, this message translates to:
  /// **'Para recuperar la lista si pierdes el móvil.'**
  String get backupRecoveryHint;

  /// Antes de aplicar una copia recibida o pegada.
  ///
  /// In es, this message translates to:
  /// **'¿Combinar la copia con tu lista?'**
  String get copyMergeTitle;

  /// Aviso antes de combinar una copia: puede borrar.
  ///
  /// In es, this message translates to:
  /// **'Queda el cambio más reciente de cada cosa. También se aplican sus borrados: puede quitar regalos o personas de tu lista.'**
  String get copyMergeBody;

  /// Botón que aplica la copia.
  ///
  /// In es, this message translates to:
  /// **'Combinar'**
  String get copyMergeConfirm;

  /// Texto mientras se prepara la conexión de otro móvil.
  ///
  /// In es, this message translates to:
  /// **'Preparando la conexión…'**
  String get pairingV2Preparing;

  /// Aviso bajo el QR o el enlace: caduca y no da acceso por sí solo.
  ///
  /// In es, this message translates to:
  /// **'La invitación caduca a las 24 horas y solo sirve para pedir entrada. Antes de dar acceso, compara el código que aparece en los dos móviles.'**
  String get pairingV2NoticeExpires;

  /// Título de la pantalla del enlace para un móvil lejano.
  ///
  /// In es, this message translates to:
  /// **'Comparte el enlace'**
  String get pairingV2FarTitle;

  /// Explicación del enlace que se comparte con un móvil lejano.
  ///
  /// In es, this message translates to:
  /// **'Envíaselo a quien quieras conectar. Cuando lo abra y pida entrar, aquí verás un código para compararlo.'**
  String get pairingV2FarBody;

  /// Botón que abre la hoja de compartir con el enlace.
  ///
  /// In es, this message translates to:
  /// **'Compartir el enlace'**
  String get pairingV2Share;

  /// Estado mientras nadie ha respondido a la invitación.
  ///
  /// In es, this message translates to:
  /// **'Esperando a que la otra persona pida entrar…'**
  String get pairingV2WaitingHere;

  /// Título del paso de comparar el código de seis cifras.
  ///
  /// In es, this message translates to:
  /// **'Compara el código'**
  String get pairingV2CompareTitle;

  /// Explicación en el móvil que invita al comparar el código.
  ///
  /// In es, this message translates to:
  /// **'El otro móvil enseña un código. Tiene que ser el mismo que este. Si es el mismo, toca «Coinciden». Si es distinto, toca «No coinciden».'**
  String get pairingV2HostCompareBody;

  /// Botón: los códigos coinciden.
  ///
  /// In es, this message translates to:
  /// **'Coinciden'**
  String get pairingV2Match;

  /// Botón: los códigos son distintos; se cancela.
  ///
  /// In es, this message translates to:
  /// **'No coinciden'**
  String get pairingV2NoMatch;

  /// Progreso al aprobar.
  ///
  /// In es, this message translates to:
  /// **'Dando acceso al otro móvil…'**
  String get pairingV2Approving;

  /// El anfitrión solo sabe que envió la aprobación, no si el invitado terminó.
  ///
  /// In es, this message translates to:
  /// **'Acceso enviado. El otro móvil tiene que completar la conexión.'**
  String get pairingV2HostDone;

  /// La versión de la aprobación no es compatible con este móvil.
  ///
  /// In es, this message translates to:
  /// **'Los dos móviles tienen que tener la última versión de Gift Huddle. Actualiza el que esté desfasado y vuelve a empezar.'**
  String get pairingV2VersionMismatch;

  /// Mensaje cuando se cancela o caduca la conexión en el móvil que invita.
  ///
  /// In es, this message translates to:
  /// **'La invitación se ha cancelado y ya no sirve. Puedes empezar de nuevo.'**
  String get pairingV2HostCancelled;

  /// Error genérico en el móvil que invita.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido conectar el otro móvil. Inténtalo de nuevo.'**
  String get pairingV2HostFailed;

  /// Quien invita, cuando acaba la espera que pidió el servidor.
  ///
  /// In es, this message translates to:
  /// **'Ya puedes volver a intentarlo.'**
  String get pairingRateLimitOver;

  /// No description provided for @pairingRateLimitWait.
  ///
  /// In es, this message translates to:
  /// **'Demasiados intentos. Espera un poco.'**
  String get pairingRateLimitWait;

  /// Aviso de espera cuando el servidor pide esperar su máximo (una hora) y puede que haga falta más, como el cupo diario de listas nuevas.
  ///
  /// In es, this message translates to:
  /// **'Demasiados intentos. Vuelve a intentarlo dentro de una hora o más tarde.'**
  String get pairingRateLimitLong;

  /// No description provided for @pairingRateLimitMinutes.
  ///
  /// In es, this message translates to:
  /// **'{minutes, plural, one{Demasiados intentos. Espera 1 minuto.} other{Demasiados intentos. Espera {minutes} minutos.}}'**
  String pairingRateLimitMinutes(int minutes);

  /// Error cuando no hay servidor, sincronización apagada o red.
  ///
  /// In es, this message translates to:
  /// **'Para continuar, hace falta conexión a internet y tener la sincronización encendida.'**
  String get pairingV2NotReady;

  /// Botón que sigue tras elegir la persona de un móvil (para quién es el móvil nuevo, o quién eres).
  ///
  /// In es, this message translates to:
  /// **'Continuar'**
  String get pairingV2ChooseContinue;

  /// Estado del invitado antes de ver el código.
  ///
  /// In es, this message translates to:
  /// **'Cuando el otro móvil responda, verás aquí un código para comparar.'**
  String get pairingV2GuestWaitingCode;

  /// Explicación en el móvil invitado al comparar.
  ///
  /// In es, this message translates to:
  /// **'Compara este código con el que ve la otra persona. Si son iguales, toca «Coinciden».'**
  String get pairingV2GuestCompareBody;

  /// Estado del invitado tras pulsar Coinciden.
  ///
  /// In es, this message translates to:
  /// **'Esperando a que el otro móvil dé acceso…'**
  String get pairingV2GuestWaitingApproval;

  /// Cuerpo de la hoja de éxito del invitado.
  ///
  /// In es, this message translates to:
  /// **'Ya estás en el grupo. La lista llegará en unos segundos.'**
  String get pairingV2GuestDoneBody;

  /// Mensaje del invitado al cancelar.
  ///
  /// In es, this message translates to:
  /// **'No has entrado en el grupo. Pide a quien te invitó que empiece de nuevo.'**
  String get pairingV2GuestCancelled;

  /// Aviso en Móviles de la familia: hay que volver a conectar.
  ///
  /// In es, this message translates to:
  /// **'Vuelve a conectar los móviles para la nueva sincronización'**
  String get pairingV2ReconnectTitle;

  /// Explicación del aviso de volver a conectar.
  ///
  /// In es, this message translates to:
  /// **'Cada móvil se conecta otra vez con «Conectar otro móvil» y comparando un código.'**
  String get pairingV2ReconnectBody;

  /// Móviles del grupo: la retirada de la copia que se dejó no está confirmada.
  ///
  /// In es, this message translates to:
  /// **'El acceso anterior puede seguir activo'**
  String get replacedAccessTitle;

  /// Explica qué puede seguir funcionando de la copia anterior.
  ///
  /// In es, this message translates to:
  /// **'Todavía no consta que se haya desconectado. Sus navegadores y su código de recuperación podrían seguir funcionando.'**
  String get replacedAccessBody;

  /// Título del paso del móvil que invita donde se confirma aparte de quién dice ser el móvil nuevo; name es la persona que eligió.
  ///
  /// In es, this message translates to:
  /// **'¿El otro móvil es de {name}?'**
  String pairingV2ClaimTitle(String name);

  /// Texto bajo el título del paso que confirma de quién es el móvil nuevo.
  ///
  /// In es, this message translates to:
  /// **'Confírmalo solo si es su móvil.'**
  String get pairingV2ClaimBody;

  /// Botón que confirma que el móvil nuevo es de esa persona.
  ///
  /// In es, this message translates to:
  /// **'Sí, es de {name}'**
  String pairingV2ClaimYes(String name);

  /// Botón que dice que el móvil nuevo no es de esa persona: la invitación se cancela.
  ///
  /// In es, this message translates to:
  /// **'No es suyo'**
  String get pairingV2ClaimNo;

  /// Título del aviso antes de pasar la familia de la sincronización antigua a la nueva al conectar otro móvil.
  ///
  /// In es, this message translates to:
  /// **'¿Pasar a la sincronización nueva?'**
  String get pairingV2MigrateTitle;

  /// Texto del aviso antes de pasar la familia a la sincronización nueva: no se puede deshacer y hay que volver a conectar los demás móviles.
  ///
  /// In es, this message translates to:
  /// **'Si continúas, este grupo pasa a la sincronización nueva, más segura. No se puede deshacer. Los móviles que ya estaban conectados dejan de recibir los cambios de este hasta que los vuelvas a conectar, uno a uno, con «Conectar otro móvil». No se pierde nada.'**
  String get pairingV2MigrateBody;

  /// Botón del aviso que pasa la familia a la sincronización nueva.
  ///
  /// In es, this message translates to:
  /// **'Continuar'**
  String get pairingV2MigrateContinue;

  /// Explicación de la pantalla que pide el PIN antes de unirse a otra familia sustituyendo la lista de este móvil.
  ///
  /// In es, this message translates to:
  /// **'Escribe tu PIN para volver a conectar este grupo.'**
  String get joinReplacePinPrompt;

  /// Motivo que enseña el sistema al pedir la huella o el rostro antes de sustituir la lista de este móvil.
  ///
  /// In es, this message translates to:
  /// **'Confirma que quieres volver a conectar este grupo'**
  String get joinReplaceBiometricReason;

  /// Frase bajo un móvil de la lista que espera que otro lo apruebe.
  ///
  /// In es, this message translates to:
  /// **'Espera aprobación'**
  String get devicesPeerPending;

  /// Frase bajo un móvil cuyos cambios están congelados hasta que se apruebe o se quite.
  ///
  /// In es, this message translates to:
  /// **'Cambios en pausa: espera aprobación'**
  String get devicesPeerFrozen;

  /// Frase bajo un móvil conectado que hay que volver a confirmar uno a uno.
  ///
  /// In es, this message translates to:
  /// **'Confirma de quién es'**
  String get devicesPeerReconfirm;

  /// Título del aviso de Móviles de la familia cuando hay móviles que confirmar.
  ///
  /// In es, this message translates to:
  /// **'Hay móviles por revisar'**
  String get deviceReviewNoticeTitle;

  /// Cuerpo del aviso de móviles por revisar.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{Un móvil espera que lo confirmes.} other{{count} móviles esperan que los confirmes.}}'**
  String deviceReviewNoticeBody(int count);

  /// Botón del aviso que abre la bandeja de móviles por revisar, y título de la hoja.
  ///
  /// In es, this message translates to:
  /// **'Revisar móviles'**
  String get deviceReviewOpen;

  /// Qué móvil de la bandeja se está viendo: «1 de 3».
  ///
  /// In es, this message translates to:
  /// **'{current} de {total}'**
  String deviceReviewProgress(int current, int total);

  /// Qué móvil de la bandeja se está viendo, con el nombre del móvil para distinguir dos de la misma persona: «Pixel de Aritz · 1 de 3».
  ///
  /// In es, this message translates to:
  /// **'{name} · {current} de {total}'**
  String deviceReviewProgressNamed(String name, int current, int total);

  /// Título de la bandeja cuando no queda ningún móvil por confirmar.
  ///
  /// In es, this message translates to:
  /// **'Todo revisado'**
  String get deviceReviewDoneTitle;

  /// Frase de la bandeja vacía.
  ///
  /// In es, this message translates to:
  /// **'No queda ningún móvil por confirmar.'**
  String get deviceReviewDoneBody;

  /// Fila de la hoja de un móvil: la persona dueña.
  ///
  /// In es, this message translates to:
  /// **'De quién es'**
  String get deviceDetailOwner;

  /// No description provided for @deviceDetailName.
  ///
  /// In es, this message translates to:
  /// **'Nombre'**
  String get deviceDetailName;

  /// Valor de «De quién es» cuando el móvil no tiene persona.
  ///
  /// In es, this message translates to:
  /// **'Sin persona'**
  String get deviceDetailNoPerson;

  /// Fila de la hoja de un móvil: su estado.
  ///
  /// In es, this message translates to:
  /// **'Estado'**
  String get deviceDetailStatus;

  /// Estado de un móvil activo de la familia.
  ///
  /// In es, this message translates to:
  /// **'Conectado'**
  String get deviceStatusActive;

  /// Estado de un móvil activo sin persona.
  ///
  /// In es, this message translates to:
  /// **'Conectado, sin persona'**
  String get deviceStatusNoPerson;

  /// Estado de un móvil que otro tiene que aprobar.
  ///
  /// In es, this message translates to:
  /// **'Espera aprobación'**
  String get deviceStatusPending;

  /// Estado de un móvil congelado.
  ///
  /// In es, this message translates to:
  /// **'Cambios en pausa'**
  String get deviceStatusFrozen;

  /// Estado de un móvil que hay que confirmar de nuevo.
  ///
  /// In es, this message translates to:
  /// **'Falta confirmar de quién es'**
  String get deviceStatusReconfirm;

  /// Nota en la hoja del propio móvil: no se quita desde aquí.
  ///
  /// In es, this message translates to:
  /// **'Este es tu móvil. Para dejar de sincronizarlo, usa «Dejar de sincronizar» en «Más opciones».'**
  String get deviceDetailSelfNote;

  /// Botón de la hoja de un móvil que lo saca de la familia.
  ///
  /// In es, this message translates to:
  /// **'Quitar este móvil'**
  String get deviceRemoveTitle;

  /// Frase del botón Quitar este móvil.
  ///
  /// In es, this message translates to:
  /// **'Dejará de recibir los cambios de la lista.'**
  String get deviceRemoveHint;

  /// Título del diálogo de confirmar quitar un móvil.
  ///
  /// In es, this message translates to:
  /// **'¿Quitar este móvil?'**
  String get deviceRemoveConfirmTitle;

  /// Consecuencias de quitar un móvil de la familia.
  ///
  /// In es, this message translates to:
  /// **'Deja de recibir los cambios nuevos al momento. Lo que ya tiene guardado no se le puede borrar. Lo que solo estaba en ese móvil puede perderse. No se puede deshacer.'**
  String get deviceRemoveConfirmBody;

  /// Botón de confirmar que quita el móvil.
  ///
  /// In es, this message translates to:
  /// **'Quitar móvil'**
  String get deviceRemoveConfirmAction;

  /// Título del aviso al quitar el único móvil que aprobó el cambio de persona de este.
  ///
  /// In es, this message translates to:
  /// **'Tu móvil volverá a esperar aprobación'**
  String get deviceRemoveWaitTitle;

  /// Cuerpo del aviso N7 al quitar un móvil.
  ///
  /// In es, this message translates to:
  /// **'Solo el móvil que vas a quitar aprobó el cambio de persona en el tuyo. Si lo quitas, no podrás ver las sorpresas en tu móvil hasta que otro móvil del grupo apruebe el cambio.'**
  String get deviceRemoveWaitBody;

  /// Botón del aviso N7 que sigue con quitar el móvil.
  ///
  /// In es, this message translates to:
  /// **'Quitar igualmente'**
  String get deviceRemoveWaitAction;

  /// Aviso tras quitar un móvil.
  ///
  /// In es, this message translates to:
  /// **'Móvil quitado'**
  String get deviceRemovedSnack;

  /// Error al quitar un móvil.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido quitar el móvil. Inténtalo de nuevo con conexión.'**
  String get deviceRemoveError;

  /// Pregunta al aprobar un móvil con persona.
  ///
  /// In es, this message translates to:
  /// **'¿Este móvil es de {name}?'**
  String deviceApproveQuestion(String name);

  /// Pregunta al aprobar un móvil sin persona.
  ///
  /// In es, this message translates to:
  /// **'¿Aprobar este móvil?'**
  String get deviceApproveQuestionNoPerson;

  /// Botón que aprueba el móvil de una persona.
  ///
  /// In es, this message translates to:
  /// **'Sí, es de {name}'**
  String deviceApproveYes(String name);

  /// Botón que aprueba un móvil sin persona.
  ///
  /// In es, this message translates to:
  /// **'Aprobar este móvil'**
  String get deviceApproveYesNoPerson;

  /// Deja un móvil para más tarde en la bandeja.
  ///
  /// In es, this message translates to:
  /// **'Después'**
  String get deviceApproveLater;

  /// Explicación al aprobar un móvil recién llegado.
  ///
  /// In es, this message translates to:
  /// **'Compruébalo en persona antes de aprobarlo: un móvil aprobado recibe la lista del grupo.'**
  String get deviceApproveNewcomer;

  /// Explicación al aprobar un móvil que cambió de persona.
  ///
  /// In es, this message translates to:
  /// **'Ha cambiado de persona. Si lo apruebas, podrá aprobar otros móviles del grupo.'**
  String get deviceApprovePersonChanged;

  /// Explicación al confirmar un huérfano.
  ///
  /// In es, this message translates to:
  /// **'Hay que confirmar de nuevo de quién es. Si lo apruebas, volverá a ver las sorpresas para los demás.'**
  String get deviceApproveOrphan;

  /// Explicación al confirmar de vuelta un móvil desenlazado.
  ///
  /// In es, this message translates to:
  /// **'Este móvil ya no está conectado al grupo, pero antes confirmó el tuyo. Apruébalo solo si lo reconoces.'**
  String get deviceApproveDetached;

  /// Explicación al revisar un móvil congelado.
  ///
  /// In es, this message translates to:
  /// **'Sus cambios están en pausa hasta que lo apruebes o lo quites.'**
  String get deviceApproveFrozen;

  /// Aviso tras aprobar un móvil.
  ///
  /// In es, this message translates to:
  /// **'Móvil aprobado'**
  String get deviceApprovedSnack;

  /// Error al aprobar un móvil.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido aprobar el móvil. Inténtalo de nuevo.'**
  String get deviceApproveError;

  /// Aviso cuando la ficha de un móvil cambió mientras se revisaba.
  ///
  /// In es, this message translates to:
  /// **'Han cambiado los datos del móvil. Revísalos de nuevo.'**
  String get deviceChangedNotice;

  /// Aviso tras quitar un móvil cuyo acceso en el servidor aún no se ha cortado.
  ///
  /// In es, this message translates to:
  /// **'Móvil quitado. Perderá el acceso en cuanto haya conexión.'**
  String get deviceRemovedPendingSnack;

  /// Frase añadida a la explicación de un móvil cuya ficha ya cambió: al aprobarlo podrá avalar a otros.
  ///
  /// In es, this message translates to:
  /// **'Ha cambiado de persona: si lo apruebas, podrá aprobar otros móviles del grupo.'**
  String get deviceApproveCanVouch;

  /// Título de la puerta de la versión web antes de emparejar el ordenador con un móvil.
  ///
  /// In es, this message translates to:
  /// **'Conecta este ordenador'**
  String get webGateConnectTitle;

  /// Explicación bajo el título de conectar el ordenador.
  ///
  /// In es, this message translates to:
  /// **'Solo hay que hacerlo una vez, con tu móvil. Después entrarás con el PIN o la frase que elijas.'**
  String get webGateConnectIntro;

  /// Primer paso de las instrucciones de la puerta web (conectar y desbloquear una web suspendida).
  ///
  /// In es, this message translates to:
  /// **'Abre Gift Huddle en tu móvil.'**
  String get webGateStepOpenApp;

  /// Segundo paso de conectar la web: la ruta en el móvil.
  ///
  /// In es, this message translates to:
  /// **'Ve a Ajustes › Móviles del grupo y toca «Conectar la web».'**
  String get webGateConnectStep2;

  /// Tercer paso de conectar la web: se refiere al código QR de la pantalla.
  ///
  /// In es, this message translates to:
  /// **'Escanea este código.'**
  String get webGateConnectStep3;

  /// Indicador discreto mientras la web espera a que el móvil escanee el QR.
  ///
  /// In es, this message translates to:
  /// **'Esperando al móvil…'**
  String get webGateConnectWaiting;

  /// Título del paso en que se compara el código de seis cifras con el móvil.
  ///
  /// In es, this message translates to:
  /// **'Compara el código'**
  String get webGateCompareTitle;

  /// Texto sobre el código de seis cifras.
  ///
  /// In es, this message translates to:
  /// **'Código de verificación'**
  String get webGateCompareLabel;

  /// Instrucción al comparar el código con el móvil.
  ///
  /// In es, this message translates to:
  /// **'Comprueba que en el móvil sale el mismo código, confírmalo aquí y apruébalo también en el móvil.'**
  String get webGateCompareBody;

  /// Indicador de espera mientras el móvil aprueba la conexión.
  ///
  /// In es, this message translates to:
  /// **'Esperando a que toques «Coinciden» en el móvil…'**
  String get webGateCompareWaiting;

  /// Texto que sustituye a los botones de comparar cuando la persona ya ha confirmado en la web que los códigos coinciden; solo falta que el móvil apruebe.
  ///
  /// In es, this message translates to:
  /// **'Has confirmado el código aquí'**
  String get webGateCompareConfirmed;

  /// Título cuando falla el emparejamiento de la web.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido conectar'**
  String get webGateFailedTitle;

  /// Motivo del fallo: el QR o el código caducó.
  ///
  /// In es, this message translates to:
  /// **'El código ha caducado. Empieza otra vez para ver uno nuevo.'**
  String get webGateFailedExpired;

  /// Motivo del fallo: el código del móvil era distinto.
  ///
  /// In es, this message translates to:
  /// **'Los códigos no coincidían, así que no se ha conectado nada. Empieza otra vez.'**
  String get webGateFailedMismatch;

  /// Motivo del fallo: el móvil rechazó la conexión.
  ///
  /// In es, this message translates to:
  /// **'El móvil ha rechazado la conexión. Si quieres conectar este ordenador, empieza otra vez.'**
  String get webGateFailedRejected;

  /// Motivo del fallo: sin red.
  ///
  /// In es, this message translates to:
  /// **'No hay conexión con el servidor. Comprueba tu conexión y empieza otra vez.'**
  String get webGateFailedNetwork;

  /// Motivo del fallo: el móvil canceló la conexión o la invitación ya no existe.
  ///
  /// In es, this message translates to:
  /// **'El móvil ha cancelado la conexión o el código ya no sirve. Empieza otra vez y escanea el código nuevo con el móvil.'**
  String get webGateFailedCancelled;

  /// Botón que reinicia el emparejamiento de la web con un QR nuevo.
  ///
  /// In es, this message translates to:
  /// **'Empezar otra vez'**
  String get webGateStartAgain;

  /// Título al elegir el PIN; {name} es la persona dueña del ordenador.
  ///
  /// In es, this message translates to:
  /// **'Este ordenador es de {name}'**
  String webGateChoosePinTitle(String name);

  /// Explicación al elegir el PIN o la frase de la web.
  ///
  /// In es, this message translates to:
  /// **'Elige un PIN o una frase para desbloquear Gift Huddle cada vez que abras la web en este ordenador.'**
  String get webGateChoosePinBody;

  /// Etiqueta del campo del PIN o la frase.
  ///
  /// In es, this message translates to:
  /// **'PIN o frase'**
  String get webGatePinLabel;

  /// Etiqueta del campo que repite el PIN o la frase.
  ///
  /// In es, this message translates to:
  /// **'Repite el PIN o la frase'**
  String get webGatePinRepeatLabel;

  /// Botón que muestra lo escrito en el campo del PIN.
  ///
  /// In es, this message translates to:
  /// **'Mostrar'**
  String get webGatePinShow;

  /// Botón que oculta lo escrito en el campo del PIN.
  ///
  /// In es, this message translates to:
  /// **'Ocultar'**
  String get webGatePinHide;

  /// Regla del PIN o la frase de la web.
  ///
  /// In es, this message translates to:
  /// **'6 cifras o más, o una frase de 8 caracteres o más.'**
  String get webGatePinRule;

  /// Pista al elegir el PIN de la web.
  ///
  /// In es, this message translates to:
  /// **'Puedes usar el mismo PIN que en tu móvil.'**
  String get webGatePinSameHint;

  /// Error cuando el PIN y su repetición son distintos.
  ///
  /// In es, this message translates to:
  /// **'No coinciden. Escríbelos otra vez.'**
  String get webGatePinMismatch;

  /// Aviso de que el PIN de la web no se puede recuperar.
  ///
  /// In es, this message translates to:
  /// **'Si lo olvidas, tendrás que volver a conectar este ordenador desde un móvil.'**
  String get webGatePinNoRecover;

  /// Botón que confirma el PIN elegido.
  ///
  /// In es, this message translates to:
  /// **'Continuar'**
  String get webGateContinue;

  /// Texto del botón de continuar mientras se guarda el PIN.
  ///
  /// In es, this message translates to:
  /// **'Guardando…'**
  String get webGateSaving;

  /// Título de la pantalla de desbloqueo de la web.
  ///
  /// In es, this message translates to:
  /// **'Desbloquea Gift Huddle'**
  String get webGateUnlockTitle;

  /// Explicación bajo el título de desbloquear la web.
  ///
  /// In es, this message translates to:
  /// **'Escribe el PIN o la frase que elegiste para Gift Huddle en este ordenador.'**
  String get webGateUnlockBody;

  /// Botón que desbloquea la web.
  ///
  /// In es, this message translates to:
  /// **'Desbloquear'**
  String get webGateUnlock;

  /// Texto del botón mientras se comprueba el PIN.
  ///
  /// In es, this message translates to:
  /// **'Desbloqueando…'**
  String get webGateUnlocking;

  /// Error de desbloqueo de la web.
  ///
  /// In es, this message translates to:
  /// **'PIN o frase incorrectos.'**
  String get webGateWrongPin;

  /// Error de desbloqueo de la web cuando no llega al servidor por ninguna ruta (sin red o con el servicio bloqueado). El PIN no se ha comprobado.
  ///
  /// In es, this message translates to:
  /// **'No se puede conectar con Gift Huddle.'**
  String get webGateUnlockConnectionError;

  /// Web: el servicio no responde al desbloquear; el PIN no se ha comprobado.
  ///
  /// In es, this message translates to:
  /// **'Gift Huddle no responde ahora. Vuelve a probar en un momento.'**
  String get webGateUnlockServerDown;

  /// Intentos que quedan antes de que la guarda suspenda la web.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{Te queda {count} intento.} other{Te quedan {count} intentos.}}'**
  String webGateAttemptsLeft(int count);

  /// Cuenta atrás entre intentos de desbloqueo; {seconds} son los segundos que faltan.
  ///
  /// In es, this message translates to:
  /// **'Espera {seconds} s para probar otra vez.'**
  String webGateWait(int seconds);

  /// Título cuando la web queda suspendida por intentos fallidos.
  ///
  /// In es, this message translates to:
  /// **'Demasiados intentos'**
  String get webGateSuspendedTitle;

  /// Explicación de la web suspendida.
  ///
  /// In es, this message translates to:
  /// **'Para volver a intentarlo, permítelo antes desde un móvil. No se ha borrado nada.'**
  String get webGateSuspendedBody;

  /// Segundo paso para desbloquear una web suspendida desde el móvil.
  ///
  /// In es, this message translates to:
  /// **'Ve a Ajustes › Móviles del grupo y toca «Web».'**
  String get webGateSuspendedStep2;

  /// Tercer paso para desbloquear una web suspendida desde el móvil.
  ///
  /// In es, this message translates to:
  /// **'Toca «Permitir más intentos de PIN».'**
  String get webGateSuspendedStep3;

  /// Botón que vuelve a comprobar si la web sigue suspendida.
  ///
  /// In es, this message translates to:
  /// **'Reintentar'**
  String get webGateRetry;

  /// Título cuando falla el acceso al almacén local de la web.
  ///
  /// In es, this message translates to:
  /// **'No se puede abrir el almacenamiento de este navegador.'**
  String get webGateStorageUnavailable;

  /// Explicación bajo el título cuando falla el almacén local de la web: los cambios sin subir siguen guardados y qué probar.
  ///
  /// In es, this message translates to:
  /// **'Los cambios que aún no se han subido siguen guardados. Cierra otras pestañas de Gift Huddle, comprueba que el navegador permite a este sitio guardar datos (una ventana privada puede impedirlo) y vuelve a intentarlo.'**
  String get webGateStorageUnavailableBody;

  /// Explicación bajo el título cuando los datos locales de la web no se pueden leer: no se ha borrado nada.
  ///
  /// In es, this message translates to:
  /// **'No se ha borrado nada. Vuelve a intentarlo; si sigue igual, recarga la página.'**
  String get webGateStartupDamagedBody;

  /// Título cuando la familia ha quitado este ordenador o la lista ya no existe.
  ///
  /// In es, this message translates to:
  /// **'Este ordenador ya no está conectado'**
  String get webGateDisconnectedTitle;

  /// Explicación de la web desconectada.
  ///
  /// In es, this message translates to:
  /// **'Se ha quitado del grupo desde un móvil o la lista ya no existe.'**
  String get webGateDisconnectedBody;

  /// Aviso de cambios sin subir guardados en la web desconectada.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{Hay {count} cambio sin subir. Está guardado y cifrado en este ordenador.} other{Hay {count} cambios sin subir. Están guardados y cifrados en este ordenador.}}'**
  String webGateDisconnectedUnsent(int count);

  /// Botón que empareja de nuevo la web desconectada.
  ///
  /// In es, this message translates to:
  /// **'Conectar otra vez'**
  String get webGateReconnect;

  /// Botón que borra todo lo guardado en la web desconectada.
  ///
  /// In es, this message translates to:
  /// **'Borrar los datos de Gift Huddle en este ordenador'**
  String get webGateErase;

  /// Título del diálogo que confirma borrar los datos de la web.
  ///
  /// In es, this message translates to:
  /// **'¿Borrar los datos de Gift Huddle en este ordenador?'**
  String get webGateEraseTitle;

  /// Texto del diálogo de borrar los datos sin cambios pendientes.
  ///
  /// In es, this message translates to:
  /// **'Se borra todo lo que Gift Huddle guarda aquí. No se puede deshacer.'**
  String get webGateEraseBody;

  /// Texto del diálogo de borrar los datos cuando hay cambios sin subir.
  ///
  /// In es, this message translates to:
  /// **'Se borra todo lo que Gift Huddle guarda aquí, también los cambios sin subir. No se puede deshacer.'**
  String get webGateEraseBodyUnsent;

  /// Título de la puerta web cuando la caja cifrada del ordenador está dañada.
  ///
  /// In es, this message translates to:
  /// **'Los datos de Gift Huddle en este ordenador están dañados'**
  String get webGateDamagedTitle;

  /// Explica que la caja no se puede leer y que hay que borrarla y volver a conectar el ordenador; avisa de que se pierden los cambios sin subir.
  ///
  /// In es, this message translates to:
  /// **'No se pueden leer de forma segura. Para seguir, bórralos y vuelve a conectar este ordenador desde un móvil. Perderás los cambios que no se hayan subido.'**
  String get webGateDamagedBody;

  /// Línea que recomienda quitar la web anterior desde el móvil (Ajustes, Móviles de la familia).
  ///
  /// In es, this message translates to:
  /// **'En el móvil, ve a Ajustes › Móviles del grupo y quita la web anterior.'**
  String get webGateDamagedPhoneHint;

  /// Título cuando la web ya está abierta en otra pestaña.
  ///
  /// In es, this message translates to:
  /// **'Gift Huddle está abierto en otra pestaña'**
  String get webGateOtherTabTitle;

  /// Explicación de la pestaña duplicada.
  ///
  /// In es, this message translates to:
  /// **'Solo se puede usar en una pestaña a la vez.'**
  String get webGateOtherTabBody;

  /// Botón que pasa el uso de la web a esta pestaña.
  ///
  /// In es, this message translates to:
  /// **'Usar aquí'**
  String get webGateUseHere;

  /// Aviso en la pantalla de la pestaña duplicada: usar la web aquí cierra la otra pestaña y se pierde lo que se estuviera escribiendo sin guardar.
  ///
  /// In es, this message translates to:
  /// **'Al usar la web aquí se cierra la otra pestaña. Lo que no hayas guardado en ella, como un regalo a medio escribir, se perderá.'**
  String get webGateOtherTabLoseNote;

  /// Explicación cuando la otra pestaña no soltó la web a tiempo (puede estar bloqueada); sustituye al texto normal.
  ///
  /// In es, this message translates to:
  /// **'La otra pestaña sigue abierta. Si tienes cambios pendientes, guárdalos antes de cerrarla.'**
  String get webGateOtherTabTimedOut;

  /// Aviso bajo el título de desbloquear cuando se viene de «Usar aquí»: al desbloquear se cierra la otra pestaña.
  ///
  /// In es, this message translates to:
  /// **'Al desbloquear se cierra la otra pestaña. Lo que no hayas guardado en ella se perderá.'**
  String get webGateUnlockTakeoverNote;

  /// Título mientras se espera a que la otra pestaña suelte la web.
  ///
  /// In es, this message translates to:
  /// **'Esperando a la otra pestaña'**
  String get webGateTakeoverTitle;

  /// Explicación mientras se espera a que la otra pestaña se cierre.
  ///
  /// In es, this message translates to:
  /// **'Se está cerrando para que puedas usar Gift Huddle aquí.'**
  String get webGateTakeoverBody;

  /// Cuenta atrás visible del plazo de espera; {seconds} son los segundos que faltan.
  ///
  /// In es, this message translates to:
  /// **'Si no se cierra, dejaremos de esperar en {seconds} s.'**
  String webGateTakeoverCountdown(int seconds);

  /// Botón que deja de esperar a la otra pestaña.
  ///
  /// In es, this message translates to:
  /// **'Cancelar'**
  String get webGateTakeoverCancel;

  /// Etiqueta de accesibilidad de la tapa que oculta el contenido al bloquear.
  ///
  /// In es, this message translates to:
  /// **'Gift Huddle bloqueado'**
  String get webGateLockedLabel;

  /// Título de la sección de Ajustes de la versión web.
  ///
  /// In es, this message translates to:
  /// **'Este ordenador'**
  String get webSettingsTitle;

  /// Fila de Ajustes de la web que cambia el PIN o la frase.
  ///
  /// In es, this message translates to:
  /// **'Cambiar PIN'**
  String get webSettingsChangePin;

  /// Detalle de la fila Cambiar PIN.
  ///
  /// In es, this message translates to:
  /// **'El que abre Gift Huddle en este ordenador.'**
  String get webSettingsChangePinHint;

  /// Título de la hoja que cambia el PIN o la frase de la web.
  ///
  /// In es, this message translates to:
  /// **'Cambiar PIN o frase'**
  String get webSettingsChangePinTitle;

  /// Campo del PIN o la frase actual.
  ///
  /// In es, this message translates to:
  /// **'PIN o frase actual'**
  String get webSettingsCurrentPin;

  /// Campo del PIN o la frase nuevos.
  ///
  /// In es, this message translates to:
  /// **'Nuevo PIN o frase'**
  String get webSettingsNewPin;

  /// Campo que repite el PIN o la frase nuevos.
  ///
  /// In es, this message translates to:
  /// **'Repite el nuevo PIN o la frase'**
  String get webSettingsNewPinRepeat;

  /// Error al cambiar el PIN con un actual equivocado.
  ///
  /// In es, this message translates to:
  /// **'Comprueba que has escrito bien el PIN o la frase actual.'**
  String get webSettingsCurrentWrong;

  /// Error genérico al cambiar el PIN de la web.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido cambiar. Inténtalo de nuevo.'**
  String get webSettingsChangeFailed;

  /// Aviso tras cambiar el PIN de la web.
  ///
  /// In es, this message translates to:
  /// **'Se ha cambiado el PIN o la frase.'**
  String get webSettingsPinChanged;

  /// Fila de Ajustes de la web que bloquea la sesión.
  ///
  /// In es, this message translates to:
  /// **'Bloquear ahora'**
  String get webSettingsLockNow;

  /// Fila de Ajustes de la web que saca este ordenador de la familia.
  ///
  /// In es, this message translates to:
  /// **'Olvidar este ordenador'**
  String get webSettingsForget;

  /// Detalle de la fila Olvidar este ordenador.
  ///
  /// In es, this message translates to:
  /// **'Saldrá del grupo y se borrarán los datos de Gift Huddle guardados en él.'**
  String get webSettingsForgetHint;

  /// Título del diálogo que confirma olvidar el ordenador.
  ///
  /// In es, this message translates to:
  /// **'¿Olvidar este ordenador?'**
  String get webSettingsForgetTitle;

  /// Texto del diálogo de olvidar el ordenador.
  ///
  /// In es, this message translates to:
  /// **'Este ordenador saldrá del grupo. Se borrarán los datos de Gift Huddle guardados aquí, incluidos los cambios sin subir. En tus móviles no cambia nada. Para volver a usar Gift Huddle aquí, tendrás que conectar el ordenador de nuevo.'**
  String get webSettingsForgetBody;

  /// Botón que confirma olvidar el ordenador.
  ///
  /// In es, this message translates to:
  /// **'Olvidar'**
  String get webSettingsForgetConfirm;

  /// Aviso cuando el navegador no garantiza guardar los datos de la web.
  ///
  /// In es, this message translates to:
  /// **'Si queda poco espacio, el navegador podría borrar los datos que Gift Huddle guarda aquí.'**
  String get webSettingsPersistenceDenied;

  /// No description provided for @webRecipientDeleteRejected.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido eliminar a esta persona desde la web porque afecta a los regalos en secreto de otra persona. Hazlo desde un móvil.'**
  String get webRecipientDeleteRejected;

  /// Aviso dentro de la web sobre cambios apartados por ser de una persona protegida.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{Hay {count} cambio que no se puede subir porque es para una persona protegida. Se guarda en este ordenador.} other{Hay {count} cambios que no se pueden subir porque son para una persona protegida. Se guardan en este ordenador.}}'**
  String webSetAsideNotice(int count);

  /// Línea discreta al elegir el PIN: si el código no coincidía, hay que reiniciar el emparejamiento.
  ///
  /// In es, this message translates to:
  /// **'Si los códigos no coincidían, no sigas: pulsa «Empezar otra vez».'**
  String get webGateChoosePinCheck;

  /// Título de la confirmación para reiniciar el emparejamiento al elegir el PIN.
  ///
  /// In es, this message translates to:
  /// **'¿Empezar otra vez?'**
  String get webGateRestartTitle;

  /// Explica qué pasa al reiniciar el emparejamiento al elegir el PIN.
  ///
  /// In es, this message translates to:
  /// **'Se descartará esta conexión y aparecerá un código QR nuevo. El PIN que hayas escrito no se guardará.'**
  String get webGateRestartBody;

  /// Botón que confirma reiniciar el emparejamiento.
  ///
  /// In es, this message translates to:
  /// **'Sí, empezar otra vez'**
  String get webGateRestartConfirm;

  /// Aviso dentro de la web, una vez por sesión, de los PIN fallidos desde el último desbloqueo correcto.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{Ha habido {count} intento fallido desde la última vez que se desbloqueó Gift Huddle aquí. Si no has sido tú, cambia el PIN.} other{Ha habido {count} intentos fallidos desde la última vez que se desbloqueó Gift Huddle aquí. Si no has sido tú, cambia el PIN.}}'**
  String webFailedAttemptsNotice(int count);

  /// Título de la fila de una web (un ordenador) en Móviles de la familia, con la persona de la web.
  ///
  /// In es, this message translates to:
  /// **'Web de {name}'**
  String devicesWebOf(String name);

  /// Título de la fila de una web cuya persona no se conoce.
  ///
  /// In es, this message translates to:
  /// **'Web'**
  String get devicesWebTitle;

  /// Frase de la fila de una web en Móviles de la familia.
  ///
  /// In es, this message translates to:
  /// **'Ordenador conectado a este grupo'**
  String get devicesWebHint;

  /// Estado de una web identificada que ha perdido su cadena activa de avales.
  ///
  /// In es, this message translates to:
  /// **'Este ordenador necesita un aval para ver los regalos en secreto'**
  String get devicesWebUnconfirmedHint;

  /// No description provided for @devicesWebInactiveHint.
  ///
  /// In es, this message translates to:
  /// **'Este ordenador ya no tiene un móvil que lo avale. Quítalo si no lo reconoces.'**
  String get devicesWebInactiveHint;

  /// Fila de Móviles de la familia que conecta la versión web.
  ///
  /// In es, this message translates to:
  /// **'Conectar la web'**
  String get devicesConnectWeb;

  /// Frase bajo «Conectar la web».
  ///
  /// In es, this message translates to:
  /// **'Para apuntar regalos desde el ordenador.'**
  String get devicesConnectWebHint;

  /// Título de la pantalla que conecta la web desde el móvil.
  ///
  /// In es, this message translates to:
  /// **'Conectar la web'**
  String get connectWebTitle;

  /// Explicación de qué es conectar la web, con la dirección de la web.
  ///
  /// In es, this message translates to:
  /// **'Para apuntar regalos desde el ordenador: abre web.gifthuddle.app y escanea el código que aparece.'**
  String get connectWebIntro;

  /// Aviso cuando el QR leído no es el de la web de Gift Huddle.
  ///
  /// In es, this message translates to:
  /// **'Ese código no es el de la web de Gift Huddle. Escanea el que aparece en el ordenador.'**
  String get connectWebScanInvalid;

  /// Mientras el ordenador responde tras escanear su código.
  ///
  /// In es, this message translates to:
  /// **'Esperando a que el ordenador responda…'**
  String get connectWebWaiting;

  /// Explicación de comparar el código con el que enseña el ordenador.
  ///
  /// In es, this message translates to:
  /// **'El ordenador enseña un código. Tiene que ser el mismo que este. Si es el mismo, toca «Coinciden». Si es distinto, toca «No coinciden».'**
  String get connectWebCompareBody;

  /// Mientras se da acceso al ordenador.
  ///
  /// In es, this message translates to:
  /// **'Dando acceso al ordenador…'**
  String get connectWebApproving;

  /// Título cuando el ordenador ya está conectado.
  ///
  /// In es, this message translates to:
  /// **'Ordenador conectado'**
  String get connectWebDoneTitle;

  /// Lo que falta por hacer en el ordenador al terminar.
  ///
  /// In es, this message translates to:
  /// **'En el ordenador, elige un PIN para abrir Gift Huddle.'**
  String get connectWebDoneBody;

  /// Cuando el código del ordenador ya no vale y hay que pedir otro.
  ///
  /// In es, this message translates to:
  /// **'Este código ya no vale. En el ordenador, pulsa «Empezar otra vez». Escanea el código nuevo con el móvil.'**
  String get connectWebNewQr;

  /// Botón para volver a escanear otro código del ordenador.
  ///
  /// In es, this message translates to:
  /// **'Escanear otro código'**
  String get connectWebScanAgain;

  /// No se ha podido conectar el ordenador.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido conectar el ordenador. Pulsa «Empezar otra vez» en el ordenador. Escanea el código nuevo con el móvil.'**
  String get connectWebFailed;

  /// Botón que cancela la conexión de la web mientras se espera al ordenador.
  ///
  /// In es, this message translates to:
  /// **'Cancelar conexión'**
  String get connectWebCancel;

  /// Se canceló la conexión del ordenador.
  ///
  /// In es, this message translates to:
  /// **'Se ha cancelado la conexión y el código ya no sirve. En el ordenador, pulsa «Empezar otra vez».'**
  String get connectWebCancelled;

  /// Fila de la hoja de una web que permite desbloquear otra vez.
  ///
  /// In es, this message translates to:
  /// **'Permitir más intentos de PIN'**
  String get deviceWebResume;

  /// Frase bajo «Permitir desbloquear otra vez».
  ///
  /// In es, this message translates to:
  /// **'Si la web ya no acepta el PIN tras demasiados intentos fallidos. No se borra nada.'**
  String get deviceWebResumeHint;

  /// Título de la confirmación de permitir desbloquear otra vez.
  ///
  /// In es, this message translates to:
  /// **'¿Permitir más intentos de PIN?'**
  String get deviceWebResumeTitle;

  /// Cuerpo de la confirmación de permitir desbloquear otra vez.
  ///
  /// In es, this message translates to:
  /// **'Este ordenador volverá a aceptar intentos de PIN. Hazlo solo si ha sido su dueño quien se ha equivocado.'**
  String get deviceWebResumeBody;

  /// Botón que confirma permitir desbloquear otra vez.
  ///
  /// In es, this message translates to:
  /// **'Permitir'**
  String get deviceWebResumeConfirm;

  /// Resultado de permitir desbloquear otra vez.
  ///
  /// In es, this message translates to:
  /// **'Listo. La web vuelve a aceptar el PIN.'**
  String get deviceWebResumeDone;

  /// Fallo al permitir desbloquear otra vez.
  ///
  /// In es, this message translates to:
  /// **'No se han podido permitir más intentos de PIN. Comprueba la conexión e inténtalo de nuevo.'**
  String get deviceWebResumeError;

  /// Botón de la hoja de una web que le quita el acceso.
  ///
  /// In es, this message translates to:
  /// **'Quitar esta web'**
  String get deviceRemoveWebTitle;

  /// Frase del botón Quitar esta web.
  ///
  /// In es, this message translates to:
  /// **'Este ordenador dejará de recibir los cambios de la lista.'**
  String get deviceRemoveWebHint;

  /// Título del diálogo de confirmar quitar una web.
  ///
  /// In es, this message translates to:
  /// **'¿Quitar esta web?'**
  String get deviceRemoveWebConfirmTitle;

  /// Consecuencias de quitar una web de la familia.
  ///
  /// In es, this message translates to:
  /// **'Este ordenador dejará de tener acceso y de recibir los cambios nuevos al momento. Lo que ya tiene en pantalla no se le puede borrar. Lo que solo estaba en ese ordenador puede perderse. No se puede deshacer.'**
  String get deviceRemoveWebConfirmBody;

  /// Botón de confirmar que quita la web.
  ///
  /// In es, this message translates to:
  /// **'Quitar web'**
  String get deviceRemoveWebConfirmAction;

  /// Aviso tras quitar una web.
  ///
  /// In es, this message translates to:
  /// **'Web quitada'**
  String get deviceRemovedWebSnack;

  /// Aviso tras quitar una web cuyo acceso en el servidor aún no se ha cortado.
  ///
  /// In es, this message translates to:
  /// **'Web quitada. El ordenador perderá el acceso en cuanto haya conexión.'**
  String get deviceRemovedWebPendingSnack;

  /// Error al quitar una web.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido quitar la web. Inténtalo de nuevo con conexión.'**
  String get deviceRemoveWebError;

  /// Estado discreto de la web: todo guardado.
  ///
  /// In es, this message translates to:
  /// **'Guardado'**
  String get webSyncSaved;

  /// Estado discreto de la web: sin conexión.
  ///
  /// In es, this message translates to:
  /// **'No se puede conectar'**
  String get webSyncOffline;

  /// Estado de la web cuando ningún móvil la ha confirmado.
  ///
  /// In es, this message translates to:
  /// **'Pendiente de confirmación desde un móvil'**
  String get webSyncAwaitingConfirm;

  /// Mensaje cuando se intenta en la web algo que solo se hace en un móvil.
  ///
  /// In es, this message translates to:
  /// **'Esto no se puede hacer desde el ordenador. Hazlo desde un móvil.'**
  String get webOperationUnavailable;

  /// Título de la hoja que avisa antes de cambiar «Este móvil es de» en una familia con otros móviles.
  ///
  /// In es, this message translates to:
  /// **'¿Cambiar de quién es este móvil?'**
  String get selfChangeConfirmTitle;

  /// Introducción de la hoja de cambio de persona.
  ///
  /// In es, this message translates to:
  /// **'Vas a decir que este móvil es de {name}. Esto cambia qué regalos y sorpresas puedes ver en él.'**
  String selfChangeConfirmIntro(String name);

  /// Introducción de la hoja de cambio de persona cuando se elige Nadie.
  ///
  /// In es, this message translates to:
  /// **'Vas a dejar este móvil sin una persona asignada. Esto cambia qué regalos y sorpresas puedes ver en él.'**
  String get selfChangeConfirmIntroNobody;

  /// Primera consecuencia del cambio de persona.
  ///
  /// In es, this message translates to:
  /// **'En este móvil dejarán de verse los regalos para {name}.'**
  String selfChangeEffectHides(String name);

  /// Primera consecuencia del cambio cuando se elige Nadie.
  ///
  /// In es, this message translates to:
  /// **'Este móvil se quedará sin persona asignada y no podrá ver sorpresas mientras siga así.'**
  String get selfChangeEffectNobody;

  /// Segunda consecuencia del cambio de persona.
  ///
  /// In es, this message translates to:
  /// **'Hasta que se apruebe el cambio desde otro móvil del grupo, en este no verás las sorpresas de nadie.'**
  String get selfChangeEffectWait;

  /// Tercera consecuencia del cambio de persona.
  ///
  /// In es, this message translates to:
  /// **'Puede que tengas que volver a confirmar algunos móviles que aprobaste desde este.'**
  String get selfChangeEffectReconfirm;

  /// Botón que confirma el cambio de persona de este móvil.
  ///
  /// In es, this message translates to:
  /// **'Cambiar de persona'**
  String get selfChangeConfirmAction;

  /// Título de la hoja que se enseña tras cambiar de persona en una familia con otros móviles.
  ///
  /// In es, this message translates to:
  /// **'Esperando aprobación de otro móvil'**
  String get selfChangePendingTitle;

  /// Cuerpo de la hoja de espera de aprobación.
  ///
  /// In es, this message translates to:
  /// **'Este móvil ya es de {name}. Otro móvil del grupo tiene que aprobarlo; mientras tanto, no verás las sorpresas de nadie.'**
  String selfChangePendingBody(String name);

  /// Cuerpo de la hoja de espera de aprobación cuando se eligió Nadie.
  ///
  /// In es, this message translates to:
  /// **'Este móvil ya no tiene una persona asignada y espera la aprobación de otro móvil del grupo. Aunque lo aprueben, no podrá ver sorpresas mientras no tenga una persona asignada.'**
  String get selfChangePendingBodyNobody;

  /// Frase de la hoja de espera cuando hay móviles sueltos por confirmar.
  ///
  /// In es, this message translates to:
  /// **'Algunos móviles que habías aprobado esperan que los confirmes otra vez.'**
  String get selfChangePendingOrphans;

  /// Título del aviso cuando se agotan los cambios de persona.
  ///
  /// In es, this message translates to:
  /// **'Este móvil ya no puede cambiar de persona'**
  String get selfChangeExhaustedTitle;

  /// Cuerpo del aviso cuando se agotan los cambios de persona.
  ///
  /// In es, this message translates to:
  /// **'Has llegado al límite de cambios de persona en este móvil. Para elegir a otra persona, vuelve a conectarlo al grupo como un móvil nuevo. Necesitarás tener a mano otro móvil del grupo.'**
  String get selfChangeExhaustedBody;

  /// Frase bajo la fila Este móvil es de mientras otro móvil no apruebe este.
  ///
  /// In es, this message translates to:
  /// **'Esperando aprobación de otro móvil'**
  String get selfWaitingHint;

  /// Título del aviso persistente de Móviles de la familia cuando otro móvil ha quitado este.
  ///
  /// In es, this message translates to:
  /// **'Han quitado este móvil del grupo'**
  String get healthRevokedTitle;

  /// Cuerpo del aviso de móvil quitado por otro.
  ///
  /// In es, this message translates to:
  /// **'Los regalos quedan ocultos en este móvil. Tus datos siguen en él, y los cambios que no llegaron a subirse están solo aquí. Para verlos y volver a sincronizar, conéctalo de nuevo en persona con otro móvil del grupo.'**
  String get healthRevokedBody;

  /// Botón del aviso de móvil quitado: lleva a unirse a la familia desde otro móvil.
  ///
  /// In es, this message translates to:
  /// **'Conectar otra vez'**
  String get healthRevokedAction;

  /// Título del aviso de sorpresas congeladas con los nombres de las personas.
  ///
  /// In es, this message translates to:
  /// **'Sorpresas en pausa para {names}'**
  String healthFrozenTitle(String names);

  /// Título del aviso de sorpresas congeladas sin nombres.
  ///
  /// In es, this message translates to:
  /// **'Sorpresas en pausa'**
  String get healthFrozenTitleGeneric;

  /// Cuerpo del aviso de sorpresas congeladas.
  ///
  /// In es, this message translates to:
  /// **'No se ha perdido nada. Para ver las sorpresas, este móvil debe tener una persona del grupo asignada y estar aprobado por otro móvil del grupo.'**
  String get healthFrozenBody;

  /// Título del aviso de Compartir cuando el último escritor del común es un móvil pendiente de aprobación.
  ///
  /// In es, this message translates to:
  /// **'Sincronización en pausa'**
  String get healthPausedTitle;

  /// Cuerpo del aviso de pausa: nombra a la persona que tenía el móvil que pide el cambio y a la persona que pide.
  ///
  /// In es, this message translates to:
  /// **'La sincronización de la lista del grupo está en pausa. El móvil de {current} pide cambiar a {requested}. Revisa la petición para reanudarla.'**
  String healthPausedBody(String current, String requested);

  /// Cuerpo del aviso de pausa cuando no se sabe de quién a quién cambia el móvil pendiente.
  ///
  /// In es, this message translates to:
  /// **'La sincronización de la lista del grupo está en pausa. Un móvil espera tu aprobación. Revisa la petición para reanudarla.'**
  String get healthPausedBodyGeneric;

  /// Frase que se añade al aviso de pausa si este móvil tiene ediciones sin compartir.
  ///
  /// In es, this message translates to:
  /// **'Tus cambios están guardados en este móvil y aún no se han compartido.'**
  String get healthPausedUnshared;

  /// Botón del aviso de pausa: abre la petición del móvil pendiente.
  ///
  /// In es, this message translates to:
  /// **'Revisar móvil'**
  String get healthPausedAction;

  /// Consecuencias de quitar un móvil que aún espera la aprobación.
  ///
  /// In es, this message translates to:
  /// **'Deja de recibir los cambios nuevos al momento. Lo que ya tiene guardado no se le puede borrar. Lo que ese móvil hizo mientras esperaba la aprobación puede no llegar. Lo que solo estaba en ese móvil puede perderse. No se puede deshacer.'**
  String get deviceRemoveConfirmBodyPending;

  /// Une los nombres de una lista: todos menos el último, y el último.
  ///
  /// In es, this message translates to:
  /// **'{head} y {last}'**
  String healthNamesAnd(String head, String last);

  /// Fila discreta de Móviles de la familia: la generación actual se acerca a su límite.
  ///
  /// In es, this message translates to:
  /// **'Conviene renovar la lista pronto'**
  String get healthRenewSoon;

  /// Cabecera de las filas de accesos sin respaldo y bajas a medias.
  ///
  /// In es, this message translates to:
  /// **'Por resolver'**
  String get healthResolveSection;

  /// Fila: un acceso del servidor que no figura en la lista de móviles.
  ///
  /// In es, this message translates to:
  /// **'Acceso sin identificar'**
  String get healthUnbackedTitle;

  /// Explicación de la fila Acceso sin respaldo.
  ///
  /// In es, this message translates to:
  /// **'Un acceso al servidor no figura en la lista de móviles del grupo. Si no lo reconoces, retíralo.'**
  String get healthUnbackedBody;

  /// Identificador corto de un acceso sin respaldo.
  ///
  /// In es, this message translates to:
  /// **'Referencia: {ref}'**
  String healthUnbackedRef(String ref);

  /// Botón de la fila Acceso sin respaldo y de su confirmación.
  ///
  /// In es, this message translates to:
  /// **'Retirar acceso'**
  String get healthUnbackedAction;

  /// Título de la confirmación de retirar un acceso sin respaldo.
  ///
  /// In es, this message translates to:
  /// **'¿Retirar este acceso?'**
  String get healthUnbackedConfirmTitle;

  /// Cuerpo de la confirmación de retirar un acceso sin respaldo.
  ///
  /// In es, this message translates to:
  /// **'Se corta el acceso de ese móvil al servidor del grupo. Si era un móvil tuyo, tendrás que conectarlo otra vez en persona. No se puede deshacer.'**
  String get healthUnbackedConfirmBody;

  /// Resultado de retirar un acceso sin respaldo.
  ///
  /// In es, this message translates to:
  /// **'Acceso retirado'**
  String get healthUnbackedDone;

  /// Fila: un móvil con el acceso ya cortado pero sin baja completa.
  ///
  /// In es, this message translates to:
  /// **'Baja a medias: {name}'**
  String healthDepartedTitle(String name);

  /// Explicación de la fila Baja a medias.
  ///
  /// In es, this message translates to:
  /// **'Ya no tiene acceso al servidor, pero falta completar su baja en la lista de móviles para actualizar los permisos y las claves.'**
  String get healthDepartedBody;

  /// Botón de la fila Baja a medias.
  ///
  /// In es, this message translates to:
  /// **'Completar la baja'**
  String get healthDepartedAction;

  /// Resultado de completar una baja.
  ///
  /// In es, this message translates to:
  /// **'Baja completada'**
  String get healthDepartedDone;

  /// Etiqueta accesible mientras se resuelve una fila.
  ///
  /// In es, this message translates to:
  /// **'Un momento'**
  String get healthResolveBusy;

  /// Error de red al resolver una fila.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido completar. Comprueba la conexión e inténtalo de nuevo.'**
  String get healthResolveError;

  /// Botón para repetir la acción que falló.
  ///
  /// In es, this message translates to:
  /// **'Reintentar'**
  String get healthRetry;

  /// Resultado de retirar un acceso cuando otro móvil ya lo respalda: no se ha retirado nada.
  ///
  /// In es, this message translates to:
  /// **'Ya no hace falta quitar este acceso.'**
  String get healthUnbackedNotNeeded;

  /// Frase bajo el título de la hoja ¿De quién es este móvil? en una familia con la sincronización nueva: la elección se comparte y afecta a lo que se ve.
  ///
  /// In es, this message translates to:
  /// **'La persona que elijas determina qué regalos y sorpresas puedes ver en este móvil. El cambio se comparte con los demás móviles del grupo.'**
  String get settingsSelfSheetHintV2;

  /// Fila de la hoja de una persona que abre la protección de sus regalos.
  ///
  /// In es, this message translates to:
  /// **'Regalos en secreto'**
  String get protectionRowTitle;

  /// Frase bajo la fila de regalos en secreto.
  ///
  /// In es, this message translates to:
  /// **'Que {name} no vea sus regalos en su móvil.'**
  String protectionRowHint(String name);

  /// Estado de la protección: sin proteger.
  ///
  /// In es, this message translates to:
  /// **'Desactivados'**
  String get protectionStatusOff;

  /// Estado de la protección: pedida, a la espera de un móvil con permiso.
  ///
  /// In es, this message translates to:
  /// **'Por confirmar'**
  String get protectionStatusRequested;

  /// Estado de la protección: activa.
  ///
  /// In es, this message translates to:
  /// **'Activos'**
  String get protectionStatusActive;

  /// Título de la hoja de protección de una persona.
  ///
  /// In es, this message translates to:
  /// **'Regalos en secreto para {name}'**
  String protectionSheetTitle(String name);

  /// Explicación de la protección de una persona.
  ///
  /// In es, this message translates to:
  /// **'Con la protección activa, {name} no ve en su móvil qué regalos hay para {name} ni cuántos son. La app también oculta en el móvil y en la web los planes de compra de sus deseos.'**
  String protectionIntro(String name);

  /// Primera consecuencia de activar la protección.
  ///
  /// In es, this message translates to:
  /// **'Los demás móviles del grupo con permiso siguen viéndolos y editándolos.'**
  String get protectionEffectOthers;

  /// Explica cómo se ocultan los regalos ya recibidos y el límite de esa protección en el nuevo formato.
  ///
  /// In es, this message translates to:
  /// **'La app también oculta los regalos que ya habían llegado al móvil de {name}. En el nuevo formato, alguien que modifique la app o lea sus datos internos podría ver las sorpresas.'**
  String protectionEffectKept(String name);

  /// Tercera consecuencia: la confirmación la da un móvil con permiso.
  ///
  /// In es, this message translates to:
  /// **'Hace falta un móvil con permiso que lo confirme.'**
  String get protectionEffectConfirm;

  /// Botón que pide activar la protección.
  ///
  /// In es, this message translates to:
  /// **'Pedir protección'**
  String get protectionRequest;

  /// Título del estado pedido.
  ///
  /// In es, this message translates to:
  /// **'Protección pedida'**
  String get protectionRequestedTitle;

  /// Explicación del estado pedido cuando este móvil no puede confirmar.
  ///
  /// In es, this message translates to:
  /// **'Esperando a un móvil con permiso que la confirme. Hasta entonces, los regalos de {name} no se muestran en ningún móvil.'**
  String protectionWaitingBody(String name);

  /// Explicación del estado pedido cuando este móvil puede confirmar.
  ///
  /// In es, this message translates to:
  /// **'Este móvil tiene permiso para confirmarla. Al activarla, los regalos de {name} dejan de mostrarse en su móvil.'**
  String protectionConfirmBody(String name);

  /// Botón que confirma la protección pedida.
  ///
  /// In es, this message translates to:
  /// **'Activar ahora'**
  String get protectionActivate;

  /// Título del estado activo.
  ///
  /// In es, this message translates to:
  /// **'Protección activa'**
  String get protectionActiveTitle;

  /// Explicación del estado activo.
  ///
  /// In es, this message translates to:
  /// **'{name} no ve ninguno de sus regalos en su móvil.'**
  String protectionActiveBody(String name);

  /// Botón que desactiva la protección.
  ///
  /// In es, this message translates to:
  /// **'Desactivar protección'**
  String get protectionDeactivate;

  /// Título del diálogo de confirmación al desactivar.
  ///
  /// In es, this message translates to:
  /// **'¿Desactivar los regalos en secreto para {name}?'**
  String protectionDeactivateTitle(String name);

  /// Cuerpo del diálogo de confirmación al desactivar.
  ///
  /// In es, this message translates to:
  /// **'Los regalos en secreto para {name} que estén disponibles en este móvil pasarán a la lista de regalos compartidos. Se incluyen los de cualquier año y los pendientes en este móvil. Los planes de compra seguirán ocultos para {name}.'**
  String protectionDeactivateBody(String name);

  /// Botón rojo del diálogo al desactivar.
  ///
  /// In es, this message translates to:
  /// **'Desactivar'**
  String get protectionDeactivateConfirm;

  /// Aviso cuando este móvil no puede desactivar la protección.
  ///
  /// In es, this message translates to:
  /// **'Este móvil no puede desactivarla ahora. Hace falta un móvil con acceso a los regalos en secreto de {name}.'**
  String protectionCannotDeactivate(String name);

  /// Hoja de regalos en secreto en el móvil de la propia persona: no puede desactivarla ella.
  ///
  /// In es, this message translates to:
  /// **'Solo otra persona del grupo puede cambiarlo, desde su móvil.'**
  String get protectionOnlyOthersChange;

  /// Aviso al intentar quitar la protección mientras queda pendiente el borrado de un regalo de esa persona.
  ///
  /// In es, this message translates to:
  /// **'Espera a que termine el borrado pendiente o pulsa Deshacer antes de quitar la protección.'**
  String get protectionWaitForGiftDeletion;

  /// Aviso cuando falla pedir, activar o desactivar la protección.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido cambiar la protección. No se ha modificado nada.'**
  String get protectionChangeFailed;

  /// Aviso en la hoja de protección cuando ningún móvil de otra persona podría confirmarla y este móvil no es de la persona destinataria.
  ///
  /// In es, this message translates to:
  /// **'Para proteger los regalos de {name} hace falta un móvil de otra persona del grupo. En Ajustes, elige de quién es este móvil en «Este móvil es de». Aprueba el cambio desde otro móvil o conecta otro móvil al grupo. Si ya lo has hecho, sincroniza.'**
  String protectionNeedConfirmer(String name);

  /// Aviso en la hoja de protección cuando ningún móvil de otra persona podría confirmarla y este móvil es el de la propia persona destinataria.
  ///
  /// In es, this message translates to:
  /// **'Desde este móvil no se pueden proteger los regalos de {name}. Pide a otra persona del grupo que lo haga desde el suyo.'**
  String protectionNeedConfirmerOwn(String name);

  /// Aviso cuando este móvil aún espera la aprobación de su persona y por eso no puede pedir la protección.
  ///
  /// In es, this message translates to:
  /// **'Falta que alguien del grupo apruebe desde otro móvil el cambio en «Este móvil es de». Hasta entonces no puedes pedir protección para los regalos de {name}.'**
  String protectionRequesterPending(String name);

  /// Aviso cuando este móvil fue retirado de la familia.
  ///
  /// In es, this message translates to:
  /// **'Este móvil ya no forma parte del grupo, así que no puede pedir la protección de los regalos de {name}.'**
  String protectionRequesterRevoked(String name);

  /// Aviso cuando la identidad de este móvil es ambigua y no puede pedir la protección.
  ///
  /// In es, this message translates to:
  /// **'No se sabe con seguridad de quién es este móvil, así que no puede pedir la protección de los regalos de {name}. Sincroniza e inténtalo de nuevo.'**
  String protectionRequesterAmbiguous(String name);

  /// Aviso cuando la persona destinataria ya no existe o está archivada.
  ///
  /// In es, this message translates to:
  /// **'{name} ya no está en la lista. No se puede pedir protección para sus regalos.'**
  String protectionRecipientUnavailable(String name);

  /// Aviso cuando no se puede leer el registro de móviles de la familia.
  ///
  /// In es, this message translates to:
  /// **'Este móvil todavía no está al día con el grupo. Sincroniza e inténtalo de nuevo.'**
  String get protectionRegistryUnavailable;

  /// Bloque fijo y borroso que ocupa el lugar de los regalos de una persona protegida; sin cifras.
  ///
  /// In es, this message translates to:
  /// **'Regalos en secreto para {name}'**
  String secretBlockTitle(String name);

  /// Frase bajo el bloque de regalos en secreto.
  ///
  /// In es, this message translates to:
  /// **'Este móvil no los muestra.'**
  String get secretBlockNote;

  /// Motivo por el que no se pueden guardar o elegir los regalos de una persona protegida.
  ///
  /// In es, this message translates to:
  /// **'Los regalos de {name} están en secreto y no se pueden guardar así.'**
  String protectionReason_protectedPerson(String name);

  /// Motivo por el que no se pueden guardar o elegir los regalos de una persona protegida.
  ///
  /// In es, this message translates to:
  /// **'Este móvil no tiene acceso a los regalos en secreto para {name}. Pide ayuda a alguien del grupo que tenga un móvil con permiso.'**
  String protectionReason_noEntitlement(String name);

  /// Motivo por el que no se pueden guardar o elegir los regalos de una persona protegida.
  ///
  /// In es, this message translates to:
  /// **'Este móvil es de {name}. Aquí no puedes crear ni ver regalos en secreto para {name}.'**
  String protectionReason_ownRequestsRestricted(String name);

  /// Motivo por el que no se pueden guardar o elegir los regalos de una persona protegida.
  ///
  /// In es, this message translates to:
  /// **'Este móvil todavía no puede abrir los regalos en secreto de {name}. Sincroniza con otro móvil que tenga acceso.'**
  String protectionReason_missingEpochKey(String name);

  /// Motivo por el que no se pueden guardar o elegir los regalos de una persona protegida.
  ///
  /// In es, this message translates to:
  /// **'Falta que un móvil con permiso confirme la protección de {name}.'**
  String protectionReason_protectionPending(String name);

  /// Motivo por el que no se pueden guardar o elegir los regalos de una persona protegida.
  ///
  /// In es, this message translates to:
  /// **'No se puede abrir una parte de los regalos de {name}. No se ha cambiado nada: recupera el acceso antes de seguir.'**
  String protectionReason_unreadableSlot(String name);

  /// Motivo por el que no se pueden guardar o elegir los regalos de una persona protegida.
  ///
  /// In es, this message translates to:
  /// **'Has llegado al límite de regalos en secreto para {name}. Elimina alguno para poder añadir más.'**
  String protectionReason_blockFull(String name);

  /// Motivo por el que no se pueden guardar o elegir los regalos de una persona protegida.
  ///
  /// In es, this message translates to:
  /// **'Este regalo supera el límite del formato anterior. Está guardado en este móvil.'**
  String protectionReason_giftTooLarge(String name);

  /// Motivo por el que no se pueden guardar o elegir los regalos de una persona protegida.
  ///
  /// In es, this message translates to:
  /// **'Este móvil ha llegado a su límite de regalos en secreto. Pide a alguien que añada los nuevos desde otro móvil con permiso.'**
  String protectionReason_writerSlotsFull(String name);

  /// Motivo por el que no se pueden guardar o elegir los regalos de una persona protegida.
  ///
  /// In es, this message translates to:
  /// **'Ahora mismo no se pueden añadir más regalos en secreto a la lista del grupo.'**
  String protectionReason_slotsFull(String name);

  /// Motivo por el que no se pueden guardar o elegir los regalos de una persona protegida.
  ///
  /// In es, this message translates to:
  /// **'Los regalos en secreto necesitan que este móvil esté conectado al grupo con la versión nueva.'**
  String protectionReason_requiresV2(String name);

  /// Se añade tras el motivo cuando un regalo para una persona protegida se rechaza.
  ///
  /// In es, this message translates to:
  /// **'No se ha guardado el regalo.'**
  String get giftProtectedRejected;

  /// Aviso cuando un regalo secreto se guarda cifrado en este móvil pero aún no en la lista.
  ///
  /// In es, this message translates to:
  /// **'Guardado solo en este móvil. Aún falta añadirlo a la lista y compartirlo.'**
  String get giftSavedLocally;

  /// Acción del aviso de guardado local.
  ///
  /// In es, this message translates to:
  /// **'Ver pendientes'**
  String get giftSavedLocallyAction;

  /// Explicación de la restricción de las peticiones propias en el editor.
  ///
  /// In es, this message translates to:
  /// **'Con la protección activa, no puedes añadir ni ver regalos para ti en este móvil. Pide a otra persona del grupo que apunte el regalo.'**
  String get giftOwnRequestRestricted;

  /// Título de la hoja de regalos pendientes de guardar o compartir.
  ///
  /// In es, this message translates to:
  /// **'Regalos pendientes'**
  String get pendingGiftsTitle;

  /// Explicación de la hoja de regalos pendientes.
  ///
  /// In es, this message translates to:
  /// **'Estos regalos están cifrados y solo se guardan en este móvil. Aún no aparecen en la lista compartida del grupo. Si pierdes el móvil antes de que se añadan a la lista, perderás también estos regalos.'**
  String get pendingGiftsIntro;

  /// Botón que reintenta guardar los regalos pendientes de una persona.
  ///
  /// In es, this message translates to:
  /// **'Reintentar'**
  String get pendingGiftsRetry;

  /// Texto del botón mientras reintenta.
  ///
  /// In es, this message translates to:
  /// **'Reintentando'**
  String get pendingGiftsRetrying;

  /// Resultado de reintentar cuando siguen pendientes.
  ///
  /// In es, this message translates to:
  /// **'Todavía no hay sitio. Los regalos siguen guardados solo en este móvil.'**
  String get pendingGiftsStill;

  /// Aviso cuando falla el reintento.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido reintentar. Los regalos siguen guardados en este móvil.'**
  String get pendingGiftsRetryError;

  /// No description provided for @pendingGiftsAwaitingShare.
  ///
  /// In es, this message translates to:
  /// **'Guardado en el móvil, pendiente de compartir.'**
  String get pendingGiftsAwaitingShare;

  /// Aviso del número de regalos guardados que aún no se han compartido.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{{count} regalo pendiente de compartir} other{{count} regalos pendientes de compartir}}'**
  String pendingGiftsShareNotice(int count);

  /// Título cuando ya no quedan pendientes.
  ///
  /// In es, this message translates to:
  /// **'Todo guardado'**
  String get pendingGiftsDoneTitle;

  /// Cuerpo cuando ya no quedan pendientes.
  ///
  /// In es, this message translates to:
  /// **'Ya no queda ningún regalo pendiente.'**
  String get pendingGiftsDoneBody;

  /// Título de la hoja de pendientes cuando han quitado este móvil de la familia.
  ///
  /// In es, this message translates to:
  /// **'Este móvil ya no está en el grupo'**
  String get pendingGiftsRemovedTitle;

  /// Mensaje genérico sobre los cambios locales tras quitar el móvil. No menciona personas, regalos ni cantidades.
  ///
  /// In es, this message translates to:
  /// **'Los cambios que no llegaron a subirse siguen solo en este móvil.'**
  String get pendingGiftsRemovedBody;

  /// Aviso discreto con el número de regalos pendientes.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{{count} regalo pendiente de guardar} other{{count} regalos pendientes de guardar}}'**
  String pendingGiftsNotice(int count);

  /// Acción del aviso de regalos pendientes.
  ///
  /// In es, this message translates to:
  /// **'Ver'**
  String get pendingGiftsNoticeAction;

  /// Título de la columna derecha de Personas en escritorio: la próxima ocasión, las demás y el presupuesto de la casa.
  ///
  /// In es, this message translates to:
  /// **'Resumen'**
  String get peopleSummaryTitle;

  /// Frase sobre los botones de ocasión en la lista vacía de una persona (escritorio): cada botón abre el editor con esa ocasión.
  ///
  /// In es, this message translates to:
  /// **'O apunta el primero para una próxima ocasión'**
  String get giftsEmptyOccasionsHint;

  /// Regalos comprados de una ocasión, abreviado, en las filas de 56 px de «Resumen» y de encima de la lista de Personas (escritorio).
  ///
  /// In es, this message translates to:
  /// **'{done} de {total} {total, plural, one{comprado} other{comprados}}'**
  String occasionGiftsBoughtShort(int done, int total);

  /// Título de la pantalla de inicio del tablero de la web de escritorio y de su sección en la barra lateral.
  ///
  /// In es, this message translates to:
  /// **'Hoy'**
  String get boardToday;

  /// Título de los carriles del tablero «Hoy» (web de escritorio).
  ///
  /// In es, this message translates to:
  /// **'Qué toca ahora'**
  String get boardNowTitle;

  /// Subtítulo del tablero «Hoy»: la fecha de hoy y los regalos comprados.
  ///
  /// In es, this message translates to:
  /// **'{date} · {bought} de {total, plural, one{{total} regalo comprado} other{{total} regalos comprados}}'**
  String boardSubtitle(String date, int bought, int total);

  /// Carril del tablero: regalos que todavía son una idea.
  ///
  /// In es, this message translates to:
  /// **'Por decidir'**
  String get boardLaneDecide;

  /// Carril del tablero: regalos decididos que faltan por comprar.
  ///
  /// In es, this message translates to:
  /// **'Por comprar'**
  String get boardLaneBuy;

  /// Carril del tablero: regalos comprados que no han llegado a casa.
  ///
  /// In es, this message translates to:
  /// **'Por llegar'**
  String get boardLaneArrive;

  /// Carril del tablero: regalos en casa que faltan por envolver.
  ///
  /// In es, this message translates to:
  /// **'Por envolver'**
  String get boardLaneWrap;

  /// Carril del tablero: regalos envueltos, listos para entregar.
  ///
  /// In es, this message translates to:
  /// **'Listo'**
  String get boardLaneReady;

  /// Carril del tablero sin regalos.
  ///
  /// In es, this message translates to:
  /// **'Nada por aquí'**
  String get boardLaneEmpty;

  /// Acción de accesibilidad de una fila del tablero: pasar el regalo al carril indicado.
  ///
  /// In es, this message translates to:
  /// **'Mover a «{lane}»'**
  String boardMoveTo(String lane);

  /// El «+» de la cabecera de un carril del tablero (ayuda y lector de pantalla).
  ///
  /// In es, this message translates to:
  /// **'Añadir regalo a «{lane}»'**
  String boardLaneAdd(String lane);

  /// Aviso (y anuncio para lectores de pantalla) tras pasar un regalo a otro carril del tablero, arrastrándolo o con el teclado.
  ///
  /// In es, this message translates to:
  /// **'{item}: {lane}'**
  String boardGiftMoved(String item, String lane);

  /// Frase bajo el título de Ocasiones en la web de escritorio.
  ///
  /// In es, this message translates to:
  /// **'Elige una ocasión para ver su tablero.'**
  String get boardOccasionsHint;

  /// Enlace al final de la tira de ocasiones de Hoy, a la pantalla Ocasiones, con cuántas ocasiones hay en total.
  ///
  /// In es, this message translates to:
  /// **'Ver todas ({count})'**
  String boardSeeAll(int count);

  /// Título del estado vacío del presupuesto en la web de escritorio.
  ///
  /// In es, this message translates to:
  /// **'Nada previsto todavía'**
  String get boardBudgetEmptyTitle;

  /// Botón de la cabecera de una ocasión que abre el selector de fecha.
  ///
  /// In es, this message translates to:
  /// **'Cambiar fecha'**
  String get boardChangeDate;

  /// Etiqueta del índice de Ajustes en la web de escritorio.
  ///
  /// In es, this message translates to:
  /// **'Apartados'**
  String get boardSettingsIndex;

  /// Etiqueta de accesibilidad del panel fijo del editor de regalo, a la derecha del tablero.
  ///
  /// In es, this message translates to:
  /// **'Editor de regalo'**
  String get boardEditorLabel;

  /// Texto de una tarjeta de ocasión o de una persona de la web de escritorio cuando aún no tiene ningún regalo (en lugar de «0 de 0 comprados»).
  ///
  /// In es, this message translates to:
  /// **'Sin regalos todavía'**
  String get boardNoGiftsYet;

  /// Botón de la barra lateral de la web de escritorio que la pliega a un raíl de iconos.
  ///
  /// In es, this message translates to:
  /// **'Plegar la barra lateral'**
  String get boardSidebarCollapse;

  /// Botón del raíl de la web de escritorio que despliega la barra lateral.
  ///
  /// In es, this message translates to:
  /// **'Desplegar la barra lateral'**
  String get boardSidebarExpand;

  /// Texto del campo de búsqueda de la barra lateral de la web de escritorio.
  ///
  /// In es, this message translates to:
  /// **'Buscar un regalo'**
  String get boardSearchHint;

  /// Resultado vacío de la búsqueda de regalos de la barra lateral.
  ///
  /// In es, this message translates to:
  /// **'Ningún regalo coincide'**
  String get boardSearchNone;

  /// Etiqueta del selector que filtra por persona los carriles de «Hoy» en la web.
  ///
  /// In es, this message translates to:
  /// **'Persona'**
  String get boardPersonFilter;

  /// Opción del selector de persona de «Hoy» que enseña los regalos de todos.
  ///
  /// In es, this message translates to:
  /// **'Todas las personas'**
  String get boardPersonFilterAll;

  /// Etiqueta accesible del botón que vacía un campo de búsqueda.
  ///
  /// In es, this message translates to:
  /// **'Borrar la búsqueda'**
  String get searchClear;

  /// Cabecera de la columna del estado del regalo en la tabla de una persona (web de escritorio).
  ///
  /// In es, this message translates to:
  /// **'Estado'**
  String get boardColStatus;

  /// Cabecera de la columna de quién regala en la tabla de una persona (web de escritorio).
  ///
  /// In es, this message translates to:
  /// **'Quién regala'**
  String get boardColGiver;

  /// Cabecera de la columna de la talla o la edad en la tabla de una persona (web de escritorio).
  ///
  /// In es, this message translates to:
  /// **'Talla'**
  String get boardColSize;

  /// Título de la columna lateral de Reparto (web de escritorio) con los regalos que todavía no tienen quién los regale.
  ///
  /// In es, this message translates to:
  /// **'Sin asignar'**
  String get boardRepartoNoGiver;

  /// Texto de la columna lateral de Reparto cuando no queda ningún regalo sin quién regale.
  ///
  /// In es, this message translates to:
  /// **'Todos los regalos tienen quién los regale.'**
  String get boardRepartoNoGiverNone;

  /// Título de la columna lateral de Reparto (web de escritorio) con los regalos que parecen repetidos.
  ///
  /// In es, this message translates to:
  /// **'Posibles duplicados'**
  String get boardRepartoDuplicates;

  /// Texto de la columna lateral de Reparto cuando no hay posibles duplicados.
  ///
  /// In es, this message translates to:
  /// **'Ningún regalo parece repetido.'**
  String get boardRepartoDuplicatesNone;

  /// Etiqueta del botón de más acciones de una fila de Ajustes en la web de escritorio.
  ///
  /// In es, this message translates to:
  /// **'Más acciones de {name}'**
  String boardRowMore(String name);

  /// Título de la guía de uso y de su fila en Ajustes.
  ///
  /// In es, this message translates to:
  /// **'Cómo funciona'**
  String get tourTitle;

  /// Botón de la guía que la cierra sin llegar al final.
  ///
  /// In es, this message translates to:
  /// **'Saltar'**
  String get tourSkip;

  /// Etiqueta accesible de los puntos de la guía.
  ///
  /// In es, this message translates to:
  /// **'Página {page} de {total}'**
  String tourPageOf(int page, int total);

  /// Guía, página 1: título.
  ///
  /// In es, this message translates to:
  /// **'Apunta cada regalo'**
  String get tour1Title;

  /// Guía, página 1: una frase.
  ///
  /// In es, this message translates to:
  /// **'Elige para quién es el regalo, la ocasión y quién lo regala. Con una idea basta.'**
  String get tour1Body;

  /// Guía, página 2: título.
  ///
  /// In es, this message translates to:
  /// **'Márcalo como comprado'**
  String get tour2Title;

  /// Guía, página 2: una frase. «Pendiente de comprar» y «por llegar» son los nombres que tienen en el detalle de una ocasión (occasionPendingBuySection y occasionToArrive).
  ///
  /// In es, this message translates to:
  /// **'Toca la casilla y el regalo sale de «Pendiente de comprar» y pasa a «por llegar». Si te equivocas, lo deshaces al momento.'**
  String get tour2Body;

  /// Guía, página 3: título.
  ///
  /// In es, this message translates to:
  /// **'Personas y ocasiones'**
  String get tour3Title;

  /// Guía, página 3: una frase.
  ///
  /// In es, this message translates to:
  /// **'La lista de cada persona agrupa los regalos por ocasión, como Navidad, Reyes o cumpleaños. En «Reparto» ves quién paga cada regalo.'**
  String get tour3Body;

  /// Guía, página 4: título.
  ///
  /// In es, this message translates to:
  /// **'El grupo comparte la lista'**
  String get tour4Title;

  /// Guía, página 4: una frase.
  ///
  /// In es, this message translates to:
  /// **'Conecta otro móvil con un QR, en persona. Todo viaja cifrado y los cambios llegan solos.'**
  String get tour4Body;

  /// Guía, página 5: título.
  ///
  /// In es, this message translates to:
  /// **'Sorpresas a salvo'**
  String get tour5Title;

  /// Guía, página 5: una frase.
  ///
  /// In es, this message translates to:
  /// **'En tu móvil no se muestran los regalos que son para ti. Puedes bloquear la app con PIN o biometría. Sin cuentas ni anuncios.'**
  String get tour5Body;

  /// Guía, página 6: título.
  ///
  /// In es, this message translates to:
  /// **'También en el ordenador'**
  String get tour6Title;

  /// Guía, página 6: una frase.
  ///
  /// In es, this message translates to:
  /// **'Conecta la web una vez y tendrás la lista en una pantalla grande.'**
  String get tour6Body;

  /// Regalo de muestra de las demostraciones de la guía.
  ///
  /// In es, this message translates to:
  /// **'Patinete'**
  String get tourDemoScooter;

  /// Regalo de muestra de las demostraciones de la guía.
  ///
  /// In es, this message translates to:
  /// **'Puzle'**
  String get tourDemoPuzzle;

  /// Regalo de muestra de las demostraciones de la guía.
  ///
  /// In es, this message translates to:
  /// **'Pijama'**
  String get tourDemoPajamas;

  /// Ocasión de muestra de las demostraciones de la guía.
  ///
  /// In es, this message translates to:
  /// **'Navidad'**
  String get tourDemoChristmas;

  /// Ocasión de muestra de las demostraciones de la guía.
  ///
  /// In es, this message translates to:
  /// **'Cumpleaños'**
  String get tourDemoBirthday;

  /// Texto de la demostración de conectar dos móviles.
  ///
  /// In es, this message translates to:
  /// **'Conectado'**
  String get tourDemoConnected;

  /// Texto de la demostración de conectar dos móviles: lo que viaja va cifrado.
  ///
  /// In es, this message translates to:
  /// **'Cifrado'**
  String get tourDemoEncrypted;

  /// Texto de la demostración de privacidad: en el móvil de Aritz no se ven sus regalos.
  ///
  /// In es, this message translates to:
  /// **'Regalos en secreto'**
  String get tourDemoHidden;

  /// Fila de Ajustes y título de la pantalla del código de recuperación (24 palabras para recuperar la lista en otro móvil).
  ///
  /// In es, this message translates to:
  /// **'Código de recuperación'**
  String get settingsRecovery;

  /// Valor de la fila Código de recuperación cuando aún no hay código.
  ///
  /// In es, this message translates to:
  /// **'Sin crear'**
  String get recoveryValueNone;

  /// Valor de la fila Código de recuperación cuando la copia cifrada está lista.
  ///
  /// In es, this message translates to:
  /// **'Preparado'**
  String get recoveryValuePrepared;

  /// Valor de la fila Código de recuperación mientras se prepara o actualiza la copia.
  ///
  /// In es, this message translates to:
  /// **'Preparando'**
  String get recoveryValuePending;

  /// No description provided for @recoveryValueUnconfirmed.
  ///
  /// In es, this message translates to:
  /// **'Sin comprobar'**
  String get recoveryValueUnconfirmed;

  /// No description provided for @recoveryUnconfirmedTitle.
  ///
  /// In es, this message translates to:
  /// **'Falta comprobar el código'**
  String get recoveryUnconfirmedTitle;

  /// No description provided for @recoveryUnconfirmedBody.
  ///
  /// In es, this message translates to:
  /// **'El código aún no cuenta como guardado. Si guardaste un fichero, puedes comprobarlo. Si no, continúa con las palabras: si ya las viste, al continuar se creará un código nuevo y el anterior dejará de valer.'**
  String get recoveryUnconfirmedBody;

  /// Valor de la fila Código de recuperación cuando necesita atención.
  ///
  /// In es, this message translates to:
  /// **'Revisar'**
  String get recoveryValueAttention;

  /// Valor de la fila Código de recuperación cuando la lista se ha pasado a otro móvil.
  ///
  /// In es, this message translates to:
  /// **'Lista traspasada'**
  String get recoveryValueTransferred;

  /// Subtítulo de la pantalla Código de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Para recuperar la lista en un móvil nuevo.'**
  String get recoverySubtitle;

  /// Título del estado sin código en la pantalla Código de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Prepara un código para recuperar la lista si pierdes este móvil'**
  String get recoveryAbsentTitle;

  /// La frase siempre visible del estado sin código: al crearlo se guarda una copia cifrada, también con un solo móvil.
  ///
  /// In es, this message translates to:
  /// **'Al crear el código, la app guarda una copia cifrada para sincronizar, aunque solo tengas este móvil.'**
  String get recoveryAbsentBody;

  /// Parte plegada en «Cómo funciona» del estado sin código: qué recuperan las 24 palabras.
  ///
  /// In es, this message translates to:
  /// **'Con las 24 palabras puedes recuperar la lista sincronizada en otro móvil con los mismos permisos.'**
  String get recoveryAbsentHow;

  /// Fila que despliega el resto de la explicación en la pantalla Código de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Cómo funciona'**
  String get recoveryHowTitle;

  /// Aviso del estado sin código.
  ///
  /// In es, this message translates to:
  /// **'Quien tenga las palabras tendrá el mismo acceso a la lista que tienes en este móvil. Solo se puede recuperar lo que se haya sincronizado.'**
  String get recoveryAbsentWarn;

  /// Botón que empieza a crear el código.
  ///
  /// In es, this message translates to:
  /// **'Crear código de recuperación'**
  String get recoveryCreate;

  /// Título del estado con la copia preparada.
  ///
  /// In es, this message translates to:
  /// **'Código preparado'**
  String get recoveryPreparedTitle;

  /// Explicación del estado con la copia preparada.
  ///
  /// In es, this message translates to:
  /// **'La copia cifrada está lista. Las palabras no se pueden volver a ver: si las pierdes, cambia el código.'**
  String get recoveryPreparedBody;

  /// Título mientras se prepara o actualiza la copia de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Preparando la copia…'**
  String get recoveryPendingTitle;

  /// Explicación mientras se prepara o actualiza la copia.
  ///
  /// In es, this message translates to:
  /// **'Se está guardando la copia cifrada. Hace falta conexión; se completa sola cuando la haya.'**
  String get recoveryPendingBody;

  /// Título cuando el servidor no admite más copias hoy y la guardada no tiene las claves actuales de la familia.
  ///
  /// In es, this message translates to:
  /// **'El código todavía no cubre el último cambio'**
  String get recoveryPostponedTitle;

  /// Qué hacer mientras la copia no cubre el último cambio de móviles.
  ///
  /// In es, this message translates to:
  /// **'Al añadir o quitar móviles hace falta otra copia y hoy ya no se pueden guardar más. Hasta entonces, las palabras solas podrían no recuperar la lista: conserva este móvil y abre la app mañana con conexión.'**
  String get recoveryPostponedBody;

  /// Título del estado que necesita atención en Código de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Hay que revisar el código'**
  String get recoveryAttentionTitle;

  /// Fila y título para crear un código nuevo que sustituye al anterior.
  ///
  /// In es, this message translates to:
  /// **'Cambiar el código'**
  String get recoveryChange;

  /// Frase bajo la fila Cambiar el código.
  ///
  /// In es, this message translates to:
  /// **'Los ficheros y las palabras anteriores dejarán de servir.'**
  String get recoveryChangeHint;

  /// Fila (en rojo) que borra la copia de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Borrar el código'**
  String get recoveryRemove;

  /// Frase bajo la fila Quitar el código.
  ///
  /// In es, this message translates to:
  /// **'Las palabras dejarán de valer y se borra la copia.'**
  String get recoveryRemoveHint;

  /// Título del diálogo de confirmación al quitar el código.
  ///
  /// In es, this message translates to:
  /// **'¿Borrar el código de recuperación?'**
  String get recoveryRemoveTitle;

  /// Texto del diálogo de confirmación al quitar el código.
  ///
  /// In es, this message translates to:
  /// **'Se borra la copia de recuperación y las 24 palabras dejan de valer. Podrás crear otro código cuando quieras.'**
  String get recoveryRemoveBody;

  /// Aviso extra del diálogo de quitar el código cuando no queda otro móvil ni la web: también se retira la copia cifrada para sincronizar.
  ///
  /// In es, this message translates to:
  /// **'Como no hay otro móvil ni la web conectados, también se borra la copia cifrada para sincronizar, y la lista vuelve a estar solo en este móvil.'**
  String get recoveryRemoveSoloNote;

  /// Botón rojo que confirma quitar el código.
  ///
  /// In es, this message translates to:
  /// **'Borrar código'**
  String get recoveryRemoveConfirm;

  /// Aviso tras quitar el código de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Código borrado'**
  String get recoveryRemoved;

  /// Botón que repite lo que falló en la recuperación.
  ///
  /// In es, this message translates to:
  /// **'Reintentar'**
  String get recoveryRetry;

  /// Título del primer paso al crear el código de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Crear el código'**
  String get recoveryIntroTitle;

  /// Título del primer paso al cambiar el código de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Cambiar el código'**
  String get recoveryRotateTitle;

  /// Explicación del primer paso al crear el código.
  ///
  /// In es, this message translates to:
  /// **'Verás 24 palabras. Con ellas puedes recuperar la lista sincronizada en otro móvil con los mismos permisos.'**
  String get recoveryIntroBody;

  /// Explicación del primer paso al cambiar el código.
  ///
  /// In es, this message translates to:
  /// **'Se creará un código nuevo. El anterior dejará de valer cuando el nuevo esté preparado: los ficheros y las palabras anteriores dejarán de servir.'**
  String get recoveryRotateBody;

  /// Primera idea del aviso previo al código.
  ///
  /// In es, this message translates to:
  /// **'Apúntalas en papel o guárdalas en un gestor de contraseñas.'**
  String get recoveryPoint1;

  /// Segunda idea del aviso previo al código.
  ///
  /// In es, this message translates to:
  /// **'Quien las tenga tendrá el mismo acceso a la lista que tienes en este móvil.'**
  String get recoveryPoint2;

  /// Tercera idea del aviso previo al código.
  ///
  /// In es, this message translates to:
  /// **'No recuperan lo que nunca se sincronizó.'**
  String get recoveryPoint3;

  /// Botón que pasa al siguiente paso del código de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Continuar'**
  String get recoveryContinue;

  /// Título de la pantalla que pide el PIN antes de enseñar el código.
  ///
  /// In es, this message translates to:
  /// **'Código de recuperación'**
  String get recoveryAuthTitle;

  /// Frase de la pantalla que pide el PIN antes de enseñar el código.
  ///
  /// In es, this message translates to:
  /// **'Escribe tu PIN para ver las palabras.'**
  String get recoveryAuthMessage;

  /// Motivo que se enseña al pedir la huella o el rostro antes de enseñar el código.
  ///
  /// In es, this message translates to:
  /// **'Confirma que eres tú para ver el código de recuperación'**
  String get recoveryAuthBiometric;

  /// Texto del botón mientras se crea el código.
  ///
  /// In es, this message translates to:
  /// **'Preparando el código…'**
  String get recoveryMaking;

  /// Título del paso que enseña las palabras.
  ///
  /// In es, this message translates to:
  /// **'Tus 24 palabras'**
  String get recoveryWordsTitle;

  /// Explicación del paso que enseña las palabras.
  ///
  /// In es, this message translates to:
  /// **'Apúntalas en orden. Cuando salgas de este proceso, no podrás volver a verlas.'**
  String get recoveryWordsBody;

  /// Aviso del paso que enseña las palabras.
  ///
  /// In es, this message translates to:
  /// **'Quien tenga estas palabras tendrá el mismo acceso a la lista que tienes en este móvil. No hagas capturas de pantalla ni envíes las palabras por mensaje.'**
  String get recoveryWordsWarn;

  /// Etiqueta accesible de cada palabra del código.
  ///
  /// In es, this message translates to:
  /// **'Palabra {number}: {word}'**
  String recoveryWordItem(int number, String word);

  /// Botón que cambia las palabras por el QR.
  ///
  /// In es, this message translates to:
  /// **'Ver código QR'**
  String get recoveryShowQr;

  /// Botón que cambia el QR por las palabras.
  ///
  /// In es, this message translates to:
  /// **'Ver las palabras'**
  String get recoveryShowWords;

  /// Explicación bajo el QR de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Este QR permite recuperar la lista igual que las 24 palabras. No hagas capturas ni lo envíes por mensaje.'**
  String get recoveryQrBody;

  /// Etiqueta accesible del QR de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Código QR de recuperación'**
  String get recoveryQrLabel;

  /// Botón que pasa a comprobar las palabras.
  ///
  /// In es, this message translates to:
  /// **'Ya las he guardado'**
  String get recoveryWordsSaved;

  /// Texto que tapa las palabras cuando la app no está en primer plano.
  ///
  /// In es, this message translates to:
  /// **'Palabras ocultas'**
  String get recoveryHidden;

  /// Frase bajo Palabras ocultas.
  ///
  /// In es, this message translates to:
  /// **'Vuelve a la app para verlas.'**
  String get recoveryHiddenBody;

  /// Título del diálogo al salir de las palabras sin terminar.
  ///
  /// In es, this message translates to:
  /// **'¿Salir sin guardar las palabras?'**
  String get recoveryLeaveTitle;

  /// Texto del diálogo al salir de las palabras sin terminar.
  ///
  /// In es, this message translates to:
  /// **'No se volverán a mostrar. Si sales, tendrás que cambiar el código para ver unas nuevas.'**
  String get recoveryLeaveBody;

  /// Botón que confirma salir sin guardar las palabras.
  ///
  /// In es, this message translates to:
  /// **'Salir'**
  String get recoveryLeaveConfirm;

  /// Botón que cancela salir sin guardar las palabras.
  ///
  /// In es, this message translates to:
  /// **'Seguir aquí'**
  String get recoveryLeaveStay;

  /// Título del paso que pide tres palabras.
  ///
  /// In es, this message translates to:
  /// **'Comprueba que las has guardado'**
  String get recoveryCheckTitle;

  /// Explicación del paso que pide tres palabras por su número.
  ///
  /// In es, this message translates to:
  /// **'Escribe las palabras {a}, {b} y {c}.'**
  String recoveryCheckBody(int a, int b, int c);

  /// Etiqueta de cada campo de la comprobación.
  ///
  /// In es, this message translates to:
  /// **'Palabra {number}'**
  String recoveryCheckField(int number);

  /// Error de la comprobación de tres palabras.
  ///
  /// In es, this message translates to:
  /// **'Alguna palabra no coincide. Míralas otra vez.'**
  String get recoveryCheckWrong;

  /// Botón de la comprobación que vuelve a las palabras.
  ///
  /// In es, this message translates to:
  /// **'Ver las palabras otra vez'**
  String get recoveryCheckBack;

  /// Botón de la comprobación de tres palabras.
  ///
  /// In es, this message translates to:
  /// **'Comprobar'**
  String get recoveryCheckButton;

  /// Título final cuando la copia ya está confirmada.
  ///
  /// In es, this message translates to:
  /// **'Código preparado'**
  String get recoveryDonePreparedTitle;

  /// Texto final cuando la copia ya está confirmada.
  ///
  /// In es, this message translates to:
  /// **'Si pierdes este móvil, podrás recuperar la lista con tu código de recuperación.'**
  String get recoveryDonePreparedBody;

  /// Texto final mientras la copia aún no está confirmada.
  ///
  /// In es, this message translates to:
  /// **'Todavía no está listo: se está guardando la copia cifrada. Hace falta conexión y se completa sola.'**
  String get recoveryDonePendingBody;

  /// Botón que cierra el flujo del código cuando está preparado.
  ///
  /// In es, this message translates to:
  /// **'Listo'**
  String get recoveryDoneButton;

  /// Botón que cierra el flujo del código sin esperar a la copia.
  ///
  /// In es, this message translates to:
  /// **'Cerrar y seguir luego'**
  String get recoveryCloseLater;

  /// Título cuando el servidor no admite más copias o intentos por ahora.
  ///
  /// In es, this message translates to:
  /// **'Demasiados intentos por ahora'**
  String get recoveryProblemTooManyTitle;

  /// Qué hacer cuando se han agotado las copias o los intentos de hoy.
  ///
  /// In es, this message translates to:
  /// **'El servidor ha puesto un límite para proteger tu lista. Se conserva lo que has hecho. Inténtalo más tarde; si hoy has cambiado el código varias veces, espera a mañana.'**
  String get recoveryProblemTooManyBody;

  /// Título del problema de red al recuperar o mantener el código.
  ///
  /// In es, this message translates to:
  /// **'Sin conexión'**
  String get recoveryProblemOfflineTitle;

  /// Explicación del problema de red.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido conectar con el servidor. Se conserva lo que has hecho. Comprueba la conexión e inténtalo de nuevo.'**
  String get recoveryProblemOfflineBody;

  /// Título del problema de código incorrecto.
  ///
  /// In es, this message translates to:
  /// **'Ese código no abre ninguna lista'**
  String get recoveryProblemWrongTitle;

  /// Explicación del problema de código incorrecto.
  ///
  /// In es, this message translates to:
  /// **'Revisa las palabras o prueba con otro código. Si lo cambiaron, usa el más reciente.'**
  String get recoveryProblemWrongBody;

  /// Título del problema de código retirado.
  ///
  /// In es, this message translates to:
  /// **'Ese código ya no vale'**
  String get recoveryProblemRetiredTitle;

  /// Explicación del problema de código retirado.
  ///
  /// In es, this message translates to:
  /// **'Se cambió o se borró desde otro móvil. Busca el código más reciente.'**
  String get recoveryProblemRetiredBody;

  /// Título del problema de móvil quitado de la familia.
  ///
  /// In es, this message translates to:
  /// **'Este móvil ya no está en el grupo'**
  String get recoveryProblemRemovedTitle;

  /// Explicación del problema de móvil quitado de la familia.
  ///
  /// In es, this message translates to:
  /// **'Este código es de un móvil que se quitó del grupo. Ya no sirve para recuperar la lista.'**
  String get recoveryProblemRemovedBody;

  /// Título del problema de recuperación incompleta.
  ///
  /// In es, this message translates to:
  /// **'La recuperación se quedó a medias'**
  String get recoveryProblemIncompleteTitle;

  /// Explicación del problema de recuperación incompleta.
  ///
  /// In es, this message translates to:
  /// **'Falta una parte de la lista. Lo descargado se conserva. Inténtalo de nuevo cuando tengas conexión. Si tienes otro móvil conectado a este grupo, también puedes abrir allí la app un momento.'**
  String get recoveryProblemIncompleteBody;

  /// Título cuando no se ha aceptado el aviso de cómo se guardan las sorpresas al crear el código.
  ///
  /// In es, this message translates to:
  /// **'Falta aceptar el aviso'**
  String get recoveryProblemNoticeTitle;

  /// Explicación cuando falta aceptar el aviso de las sorpresas.
  ///
  /// In es, this message translates to:
  /// **'Para preparar el código hay que aceptar antes «Cómo se guardan las sorpresas». No ha cambiado nada: pulsa «Continuar» para verlo otra vez.'**
  String get recoveryProblemNoticeBody;

  /// Título del problema de operación pendiente.
  ///
  /// In es, this message translates to:
  /// **'Hay otra operación en marcha'**
  String get recoveryProblemBusyTitle;

  /// Explicación del problema de operación pendiente.
  ///
  /// In es, this message translates to:
  /// **'Espera un momento e inténtalo de nuevo.'**
  String get recoveryProblemBusyBody;

  /// Título del problema de copia no soportada o dañada.
  ///
  /// In es, this message translates to:
  /// **'No se puede abrir esta copia'**
  String get recoveryProblemUnsupportedTitle;

  /// Explicación del problema de copia no soportada o dañada.
  ///
  /// In es, this message translates to:
  /// **'Puede que haga falta actualizar la app, o que la copia esté dañada.'**
  String get recoveryProblemUnsupportedBody;

  /// Título del problema de recuperación no disponible.
  ///
  /// In es, this message translates to:
  /// **'No disponible ahora'**
  String get recoveryProblemUnavailableTitle;

  /// Explicación del problema de recuperación no disponible.
  ///
  /// In es, this message translates to:
  /// **'La recuperación no está disponible en este móvil.'**
  String get recoveryProblemUnavailableBody;

  /// Título en la pantalla del código de recuperación cuando este móvil ha perdido los datos de su código
  ///
  /// In es, this message translates to:
  /// **'Este móvil ya no conoce tu código'**
  String get recoveryProblemLostTitle;

  /// Explicación de recoveryProblemLostTitle
  ///
  /// In es, this message translates to:
  /// **'Crea uno nuevo. El anterior dejará de funcionar.'**
  String get recoveryProblemLostBody;

  /// Pantalla de bloqueo cuando «Borrar todo» no pudo terminar; debajo, el botón lockRetry
  ///
  /// In es, this message translates to:
  /// **'No se ha podido terminar de borrar todo. Inténtalo otra vez.'**
  String get eraseIncomplete;

  /// Título de la pantalla de reparación, cuando los datos de este móvil no se pueden abrir
  ///
  /// In es, this message translates to:
  /// **'No se ha podido abrir tu grupo'**
  String get repairTitle;

  /// Explicación de repairTitle
  ///
  /// In es, this message translates to:
  /// **'No se ha borrado nada: tus datos siguen en este móvil.'**
  String get repairBody;

  /// Pantalla de reparación: qué se puede hacer con el código de recuperación
  ///
  /// In es, this message translates to:
  /// **'Si tienes tu código de recuperación, también puedes recuperar tu grupo en otro móvil.'**
  String get repairOtherPhone;

  /// Botón que vuelve a localizar los grupos guardados en este móvil sin borrar nada
  ///
  /// In es, this message translates to:
  /// **'Reparar'**
  String get repairRebuild;

  /// Aviso cuando repairRebuild no ha podido arreglarlo
  ///
  /// In es, this message translates to:
  /// **'No se ha podido reparar. Tus datos siguen guardados.'**
  String get repairRebuildFailed;

  /// Título de la pantalla de reparación cuando una recuperación cortada no se puede continuar
  ///
  /// In es, this message translates to:
  /// **'La recuperación se quedó a medias'**
  String get repairRecoveryTitle;

  /// Explicación de repairRecoveryTitle
  ///
  /// In es, this message translates to:
  /// **'No se puede continuar, pero puedes empezar de nuevo con tu código.'**
  String get repairRecoveryBody;

  /// Botón que deja el móvil listo para recuperar otra vez
  ///
  /// In es, this message translates to:
  /// **'Empezar de nuevo'**
  String get repairStartAgain;

  /// Título del problema genérico.
  ///
  /// In es, this message translates to:
  /// **'Algo no ha salido bien'**
  String get recoveryProblemOtherTitle;

  /// Explicación del problema genérico.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido terminar. Inténtalo de nuevo. Si el problema continúa, prueba más tarde.'**
  String get recoveryProblemOtherBody;

  /// Botón de la bienvenida que abre la recuperación con las 24 palabras.
  ///
  /// In es, this message translates to:
  /// **'Usar el código de recuperación'**
  String get obHaveRecoveryCode;

  /// Título de la pantalla donde se escriben las 24 palabras.
  ///
  /// In es, this message translates to:
  /// **'Recuperar la lista'**
  String get recoverTitle;

  /// Explicación de la pantalla donde se escriben las 24 palabras.
  ///
  /// In es, this message translates to:
  /// **'Escribe las 24 palabras en orden o escanea el código QR de recuperación.'**
  String get recoverBody;

  /// Etiqueta de cada campo de palabra al recuperar.
  ///
  /// In es, this message translates to:
  /// **'Palabra {number}'**
  String recoverWordField(int number);

  /// Contador de palabras válidas escritas.
  ///
  /// In es, this message translates to:
  /// **'{count} de 24 palabras'**
  String recoverFilled(int count);

  /// Botón que pega las 24 palabras de golpe.
  ///
  /// In es, this message translates to:
  /// **'Pegar las 24 palabras'**
  String get recoverPaste;

  /// Botón que abre la cámara para leer el QR del código.
  ///
  /// In es, this message translates to:
  /// **'Escanear el QR'**
  String get recoverScan;

  /// Botón que empieza la recuperación.
  ///
  /// In es, this message translates to:
  /// **'Recuperar la lista'**
  String get recoverSubmit;

  /// Error de una palabra que no existe.
  ///
  /// In es, this message translates to:
  /// **'Revisa cómo has escrito la palabra {number}.'**
  String recoverWordUnknown(int number);

  /// Error cuando las 24 palabras no pasan la suma de control.
  ///
  /// In es, this message translates to:
  /// **'Las palabras no forman un código válido. Comprueba que sean las de tu código y que estén en el mismo orden.'**
  String get recoverChecksum;

  /// Aviso al pegar sin texto copiado.
  ///
  /// In es, this message translates to:
  /// **'No hay nada copiado.'**
  String get recoverPasteEmpty;

  /// Aviso al pegar un texto que no tiene 24 palabras.
  ///
  /// In es, this message translates to:
  /// **'Lo copiado no tiene 24 palabras. Copia el código entero y pégalo de nuevo.'**
  String get recoverPasteWrong;

  /// Aviso al leer un QR que no es el código.
  ///
  /// In es, this message translates to:
  /// **'Ese QR no es un código de recuperación.'**
  String get recoverQrWrong;

  /// Título de la pantalla de la cámara.
  ///
  /// In es, this message translates to:
  /// **'Escanear el QR'**
  String get recoverScanTitle;

  /// Frase de la pantalla de la cámara.
  ///
  /// In es, this message translates to:
  /// **'Apunta la cámara al código QR de recuperación.'**
  String get recoverScanBody;

  /// Título mientras se recupera.
  ///
  /// In es, this message translates to:
  /// **'Recuperando la lista'**
  String get recoverProgressTitle;

  /// Frase mientras se recupera.
  ///
  /// In es, this message translates to:
  /// **'No cierres la app. Puede tardar un minuto.'**
  String get recoverProgressBody;

  /// Primer paso del progreso de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Buscando la copia'**
  String get recoverStepFind;

  /// Segundo paso del progreso de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Comprobando el código'**
  String get recoverStepCheck;

  /// Tercer paso del progreso de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Descargando la lista'**
  String get recoverStepDownload;

  /// Cuarto paso del progreso de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Guardando la lista en este móvil'**
  String get recoverStepInstall;

  /// Título del resultado al recuperar.
  ///
  /// In es, this message translates to:
  /// **'Lista recuperada'**
  String get recoverDoneTitle;

  /// Resultado: la persona a la que pertenece el móvil recuperado.
  ///
  /// In es, this message translates to:
  /// **'Este móvil es de {name}.'**
  String recoverDoneSelf(String name);

  /// Resultado: el móvil recuperado no tiene persona de Yo.
  ///
  /// In es, this message translates to:
  /// **'Falta indicar de quién es este móvil. Puedes hacerlo en Ajustes.'**
  String get recoverDoneNoSelf;

  /// Resultado: cuántas personas tiene la lista recuperada.
  ///
  /// In es, this message translates to:
  /// **'Tu lista tiene {count, plural, one{1 persona} other{{count} personas}}.'**
  String recoverDonePeople(int count);

  /// Botón que entra en la lista recuperada.
  ///
  /// In es, this message translates to:
  /// **'Entrar en la lista'**
  String get recoverEnter;

  /// Botón que vuelve a pedir las palabras tras un código que no vale.
  ///
  /// In es, this message translates to:
  /// **'Escribir otro código'**
  String get recoverOtherCode;

  /// Título de la pantalla de solo lectura tras traspasar la lista.
  ///
  /// In es, this message translates to:
  /// **'Esta lista se ha traspasado'**
  String get transferredTitle;

  /// Explicación de la pantalla de solo lectura tras traspasar la lista.
  ///
  /// In es, this message translates to:
  /// **'Tu lista está ahora en otro móvil o en otra app. Aquí puedes consultarla, pero ya no puedes editarla. No se ha borrado nada.'**
  String get transferredBody;

  /// Botón de la pantalla de lista traspasada que quita solo esta copia de este móvil
  ///
  /// In es, this message translates to:
  /// **'Quitar este grupo de este móvil'**
  String get transferredRemove;

  /// Título del diálogo que confirma transferredRemove
  ///
  /// In es, this message translates to:
  /// **'¿Quitar este grupo de este móvil?'**
  String get transferredRemoveTitle;

  /// Texto del diálogo que confirma transferredRemove
  ///
  /// In es, this message translates to:
  /// **'Se borrará solo la copia de este móvil. Después podrás empezar de nuevo o recuperar tu grupo con tu código.'**
  String get transferredRemoveBody;

  /// Botón que confirma transferredRemove
  ///
  /// In es, this message translates to:
  /// **'Quitar'**
  String get transferredRemoveConfirm;

  /// Aviso cuando transferredRemove falla
  ///
  /// In es, this message translates to:
  /// **'No se ha podido quitar. Inténtalo otra vez.'**
  String get transferredRemoveFailed;

  /// Mensaje al pedir el PIN para transferredRemove
  ///
  /// In es, this message translates to:
  /// **'Escribe tu PIN para quitar este grupo.'**
  String get transferredRemovePin;

  /// Motivo que enseña el sistema al pedir la huella o el rostro para transferredRemove
  ///
  /// In es, this message translates to:
  /// **'Quitar este grupo de este móvil'**
  String get transferredRemoveBiometric;

  /// Etiqueta de la copia que se ve tras traspasar la lista.
  ///
  /// In es, this message translates to:
  /// **'Solo lectura'**
  String get transferredReadOnly;

  /// Título del problema de código de otra familia.
  ///
  /// In es, this message translates to:
  /// **'Este móvil ya tiene un grupo'**
  String get recoveryProblemFamilyTitle;

  /// Explicación del problema de código de otra familia.
  ///
  /// In es, this message translates to:
  /// **'El código de recuperación solo sirve en un móvil vacío. No se ha cambiado nada.'**
  String get recoveryProblemFamilyBody;

  /// Título cuando la copia cifrada no ha quedado preparada.
  ///
  /// In es, this message translates to:
  /// **'La copia todavía no está lista'**
  String get recoveryProblemNotReadyTitle;

  /// Explicación cuando la copia cifrada no ha quedado preparada.
  ///
  /// In es, this message translates to:
  /// **'Las 24 palabras aún no están disponibles. Comprueba la conexión e inténtalo de nuevo.'**
  String get recoveryProblemNotReadyBody;

  /// Botón que descarta una recuperación a medias en este móvil.
  ///
  /// In es, this message translates to:
  /// **'Cancelar la recuperación'**
  String get recoverAbandon;

  /// Título del diálogo al cancelar la recuperación.
  ///
  /// In es, this message translates to:
  /// **'¿Cancelar la recuperación?'**
  String get recoverAbandonTitle;

  /// Texto del diálogo al cancelar la recuperación.
  ///
  /// In es, this message translates to:
  /// **'Si cancelas, este móvil borrará los datos temporales de la recuperación. Si en el móvil anterior ya solo podías consultar la lista, seguirá así. Podrás volver a usar el código.'**
  String get recoverAbandonBody;

  /// Botón que confirma cancelar la recuperación.
  ///
  /// In es, this message translates to:
  /// **'Cancelar recuperación'**
  String get recoverAbandonConfirm;

  /// Botón que no cancela la recuperación.
  ///
  /// In es, this message translates to:
  /// **'Seguir'**
  String get recoverAbandonKeep;

  /// Aviso cuando cancelar la recuperación falla.
  ///
  /// In es, this message translates to:
  /// **'Algo no ha salido bien. Inténtalo de nuevo en un momento.'**
  String get recoverAbandonFailed;

  /// Texto del diálogo al cancelar una recuperación cuya reclamación ya se envió.
  ///
  /// In es, this message translates to:
  /// **'En el otro móvil ya solo puedes consultar la lista. Si cancelas, seguirá así. Para recuperar la lista tendrás que volver a usar este código.'**
  String get recoverAbandonBodyClaimed;

  /// Aviso extra en los móviles que no pueden bloquear las capturas (iPhone).
  ///
  /// In es, this message translates to:
  /// **'Este móvil no puede bloquear las capturas de pantalla: no hagas ninguna.'**
  String get recoveryWordsWarnNoBlock;

  /// Título del diálogo al salir de la pantalla de recuperar con una recuperación a medias.
  ///
  /// In es, this message translates to:
  /// **'¿Salir de la recuperación?'**
  String get recoverLeaveTitle;

  /// Texto del diálogo al salir de la pantalla de recuperar con una recuperación a medias.
  ///
  /// In es, this message translates to:
  /// **'La recuperación quedará pendiente en este móvil. Podrás reanudarla o cancelarla más tarde.'**
  String get recoverLeaveBody;

  /// Título del aviso de la bienvenida cuando hay una recuperación a medias.
  ///
  /// In es, this message translates to:
  /// **'Recuperación pendiente'**
  String get recoverPendingTitle;

  /// Texto del aviso de la bienvenida cuando hay una recuperación a medias.
  ///
  /// In es, this message translates to:
  /// **'Se quedó a medias en este móvil. Reanúdala o cancélala antes de crear un grupo o unirte a otro.'**
  String get recoverPendingBody;

  /// Botón que reanuda una recuperación a medias.
  ///
  /// In es, this message translates to:
  /// **'Reanudar'**
  String get recoverResume;

  /// Título del problema de recuperación pendiente al crear o unirse a una familia.
  ///
  /// In es, this message translates to:
  /// **'Hay una recuperación a medias'**
  String get recoveryProblemPendingTitle;

  /// Explicación del problema de recuperación pendiente.
  ///
  /// In es, this message translates to:
  /// **'Reanúdala o cancélala antes de crear un grupo o unirte a otro.'**
  String get recoveryProblemPendingBody;

  /// Botón que cancela el mantenimiento atascado del código de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Cancelar la preparación'**
  String get recoveryMaintCancel;

  /// Título del diálogo al cancelar el mantenimiento del código.
  ///
  /// In es, this message translates to:
  /// **'¿Cancelar la preparación del código?'**
  String get recoveryMaintCancelTitle;

  /// Texto del diálogo al cancelar el mantenimiento del código.
  ///
  /// In es, this message translates to:
  /// **'El código que ya tengas sigue valiendo. Se deja de preparar lo que estaba en marcha.'**
  String get recoveryMaintCancelBody;

  /// Botón que confirma cancelar el mantenimiento del código.
  ///
  /// In es, this message translates to:
  /// **'Cancelar preparación'**
  String get recoveryMaintCancelConfirm;

  /// Frase de la pantalla que pide el PIN antes de quitar el código.
  ///
  /// In es, this message translates to:
  /// **'Escribe tu PIN para borrar el código.'**
  String get recoveryRemoveAuthMessage;

  /// Motivo de la huella o el rostro antes de quitar el código.
  ///
  /// In es, this message translates to:
  /// **'Confirma que quieres borrar el código de recuperación'**
  String get recoveryRemoveBiometric;

  /// Botón (en rojo) de la pantalla de solo lectura que borra todo lo de este móvil.
  ///
  /// In es, this message translates to:
  /// **'Borrar los datos de esta app'**
  String get transferredErase;

  /// Valor accesible de un paso de la recuperación ya hecho.
  ///
  /// In es, this message translates to:
  /// **'hecho'**
  String get recoverStepDoneValue;

  /// Valor accesible del paso de la recuperación que está en curso.
  ///
  /// In es, this message translates to:
  /// **'en curso'**
  String get recoverStepActiveValue;

  /// Botón de la pantalla de las palabras que abre el guardado en un fichero.
  ///
  /// In es, this message translates to:
  /// **'Guardar en un fichero'**
  String get recoveryFileAction;

  /// Título de la pantalla para guardar el código en un fichero.
  ///
  /// In es, this message translates to:
  /// **'Guardar en un fichero'**
  String get recoveryFileTitle;

  /// Explicación de la pantalla para guardar el código en un fichero.
  ///
  /// In es, this message translates to:
  /// **'También puedes guardar el código en un fichero. Quien pueda abrirlo podrá recuperar la lista con el mismo acceso que tienes en este móvil.'**
  String get recoveryFileBody;

  /// Aviso: el fichero es personal y no se envía a la familia.
  ///
  /// In es, this message translates to:
  /// **'Es un fichero personal: no lo envíes a la familia. Guárdalo donde puedas abrirlo aunque pierdas este móvil.'**
  String get recoveryFilePersonal;

  /// Casilla para proteger el fichero con una contraseña (desactivada por defecto).
  ///
  /// In es, this message translates to:
  /// **'Proteger con contraseña'**
  String get recoveryFileProtect;

  /// Aviso bajo la casilla cuando no se protege con contraseña.
  ///
  /// In es, this message translates to:
  /// **'Sin contraseña, el fichero vale tanto como las palabras: quien lo consiga puede usarlo.'**
  String get recoveryFileProtectOffHint;

  /// Texto bajo la casilla cuando se protege con contraseña.
  ///
  /// In es, this message translates to:
  /// **'Robar el fichero no basta: hace falta la contraseña.'**
  String get recoveryFileProtectOnHint;

  /// Etiqueta del campo de contraseña del fichero.
  ///
  /// In es, this message translates to:
  /// **'Contraseña'**
  String get recoveryFilePassword;

  /// Etiqueta del campo que repite la contraseña del fichero.
  ///
  /// In es, this message translates to:
  /// **'Repite la contraseña'**
  String get recoveryFilePasswordRepeat;

  /// Botón que muestra la contraseña escrita.
  ///
  /// In es, this message translates to:
  /// **'Ver'**
  String get recoveryFilePasswordShow;

  /// Botón que oculta la contraseña escrita.
  ///
  /// In es, this message translates to:
  /// **'Ocultar'**
  String get recoveryFilePasswordHide;

  /// Ayuda bajo el campo de contraseña nueva. {min} es el mínimo de caracteres.
  ///
  /// In es, this message translates to:
  /// **'Mínimo {min} caracteres. Usa el gestor de contraseñas o varias palabras elegidas al azar.'**
  String recoveryFilePasswordHelp(int min);

  /// Aviso: olvidar la contraseña inutiliza el fichero pero no las palabras.
  ///
  /// In es, this message translates to:
  /// **'Si olvidas la contraseña, no podrás abrir el fichero. Aún podrás recuperar la lista con las 24 palabras.'**
  String get recoveryFilePasswordForgot;

  /// Motivo: contraseña demasiado corta. {min} es el mínimo.
  ///
  /// In es, this message translates to:
  /// **'Es muy corta: mínimo {min} caracteres.'**
  String recoveryFilePwTooShort(int min);

  /// Motivo: contraseña demasiado larga. {max} es el máximo.
  ///
  /// In es, this message translates to:
  /// **'Es demasiado larga: máximo {max} caracteres.'**
  String recoveryFilePwTooLong(int max);

  /// Motivo: la contraseña repite un carácter o un bloque corto.
  ///
  /// In es, this message translates to:
  /// **'Se repite un mismo carácter o bloque.'**
  String get recoveryFilePwRepeated;

  /// Motivo: la contraseña es solo números.
  ///
  /// In es, this message translates to:
  /// **'No puede ser solo números.'**
  String get recoveryFilePwDigits;

  /// Motivo: la contraseña es una fila o secuencia de teclado.
  ///
  /// In es, this message translates to:
  /// **'Parece una fila o secuencia de teclas.'**
  String get recoveryFilePwKeyboard;

  /// Motivo: la contraseña contiene el nombre de la app.
  ///
  /// In es, this message translates to:
  /// **'No puede contener el nombre de la app.'**
  String get recoveryFilePwAppName;

  /// Motivo: la contraseña es una frase muy frecuente.
  ///
  /// In es, this message translates to:
  /// **'Es una frase demasiado común.'**
  String get recoveryFilePwCommon;

  /// Motivo: las dos contraseñas no coinciden.
  ///
  /// In es, this message translates to:
  /// **'Las dos contraseñas no coinciden.'**
  String get recoveryFilePwMismatch;

  /// Botón que guarda el fichero con el selector del sistema.
  ///
  /// In es, this message translates to:
  /// **'Guardar'**
  String get recoveryFileSave;

  /// Botón para guardar otra copia del fichero tras guardar una.
  ///
  /// In es, this message translates to:
  /// **'Guardar otra copia'**
  String get recoveryFileSaveAgain;

  /// Botón que comparte el fichero con la hoja de compartir del sistema.
  ///
  /// In es, this message translates to:
  /// **'Compartir'**
  String get recoveryFileShare;

  /// Texto que acompaña al fichero al compartirlo.
  ///
  /// In es, this message translates to:
  /// **'Fichero de recuperación de Gift Huddle. Es personal: no lo reenvíes a la familia.'**
  String get recoveryFileShareText;

  /// Principio del nombre del fichero guardado; se le añade la fecha y la extensión. Sin espacios, tildes ni mayúsculas.
  ///
  /// In es, this message translates to:
  /// **'gift-huddle-recuperacion'**
  String get recoveryFileStem;

  /// Título mientras se prepara la clave de la contraseña del fichero.
  ///
  /// In es, this message translates to:
  /// **'Procesando el fichero…'**
  String get recoveryFileDerivingTitle;

  /// Texto mientras se prepara la clave de la contraseña (unos segundos).
  ///
  /// In es, this message translates to:
  /// **'Mantén la app abierta. Este paso tarda unos segundos.'**
  String get recoveryFileDerivingBody;

  /// Título cuando el fichero se ha guardado y comprobado.
  ///
  /// In es, this message translates to:
  /// **'Fichero guardado'**
  String get recoveryFileSavedTitle;

  /// Texto cuando el fichero se ha guardado y el código queda comprobado.
  ///
  /// In es, this message translates to:
  /// **'Se ha vuelto a leer desde donde lo guardaste y el código está comprobado. Puedes guardar otra copia.'**
  String get recoveryFileSavedBody;

  /// Error: lo releído del destino no coincide.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido comprobar lo guardado'**
  String get recoveryFileProblemVerifyTitle;

  /// Explicación del error de relectura.
  ///
  /// In es, this message translates to:
  /// **'El fichero no se ha guardado bien. Guárdalo de nuevo, quizá en otro sitio.'**
  String get recoveryFileProblemVerifyBody;

  /// Error: no se pudo leer el fichero.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido leer el fichero'**
  String get recoveryFileProblemUnreadableTitle;

  /// Explicación del error de lectura.
  ///
  /// In es, this message translates to:
  /// **'Comprueba que el fichero está disponible en este móvil e inténtalo de nuevo.'**
  String get recoveryFileProblemUnreadableBody;

  /// Error: este móvil no puede abrir el selector de ficheros.
  ///
  /// In es, this message translates to:
  /// **'Este móvil no puede abrir el selector de ficheros'**
  String get recoveryFileProblemUnavailableTitle;

  /// Explicación del error de selector no disponible.
  ///
  /// In es, this message translates to:
  /// **'Prueba con «Compartir» o usa las 24 palabras.'**
  String get recoveryFileProblemUnavailableBody;

  /// Error: ya hay un selector abierto.
  ///
  /// In es, this message translates to:
  /// **'Ya hay un selector de ficheros abierto'**
  String get recoveryFileProblemPickerBusyTitle;

  /// Explicación del error de selector ocupado.
  ///
  /// In es, this message translates to:
  /// **'Ciérralo e inténtalo de nuevo.'**
  String get recoveryFileProblemPickerBusyBody;

  /// Error: el fichero elegido no es de recuperación.
  ///
  /// In es, this message translates to:
  /// **'No es un fichero de recuperación'**
  String get recoveryFileProblemNotFileTitle;

  /// Explicación del error de fichero no válido.
  ///
  /// In es, this message translates to:
  /// **'Elige el fichero que guardaste al crear el código. Termina en .gifthuddle.'**
  String get recoveryFileProblemNotFileBody;

  /// Se ha elegido una copia donde se pedía el fichero de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Es una copia para otro móvil'**
  String get recoveryFileProblemCopyTitle;

  /// Explica para qué sirve cada cosa.
  ///
  /// In es, this message translates to:
  /// **'No sirve para recuperar la lista: solo se abre en un móvil que ya está en el grupo. Aquí hace falta el fichero de recuperación o el código de 24 palabras.'**
  String get recoveryFileProblemCopyBody;

  /// Error: el fichero es de una versión más nueva.
  ///
  /// In es, this message translates to:
  /// **'Fichero de una versión más nueva'**
  String get recoveryFileProblemNewerTitle;

  /// Explicación del error de versión más nueva.
  ///
  /// In es, this message translates to:
  /// **'Actualiza la app e inténtalo de nuevo.'**
  String get recoveryFileProblemNewerBody;

  /// Error: contraseña incorrecta o fichero dañado.
  ///
  /// In es, this message translates to:
  /// **'Contraseña incorrecta o fichero dañado'**
  String get recoveryFileProblemPasswordTitle;

  /// Explicación del error de contraseña (no se distingue de un fichero dañado).
  ///
  /// In es, this message translates to:
  /// **'Revisa la contraseña. Si no la recuerdas, usa las 24 palabras.'**
  String get recoveryFileProblemPasswordBody;

  /// Error: el fichero es de otro código, no del vigente.
  ///
  /// In es, this message translates to:
  /// **'Este fichero es de otro código'**
  String get recoveryFileProblemNotCurrentTitle;

  /// Explicación del error de fichero de otro código.
  ///
  /// In es, this message translates to:
  /// **'Este fichero contiene un código anterior y ya no sirve. Busca un fichero más reciente o cambia el código.'**
  String get recoveryFileProblemNotCurrentBody;

  /// Aviso: este móvil ya tiene una lista y el fichero solo sirve para un móvil vacío.
  ///
  /// In es, this message translates to:
  /// **'Este móvil ya tiene una lista'**
  String get recoveryFileProblemHasFamilyTitle;

  /// Explicación del aviso de móvil con lista.
  ///
  /// In es, this message translates to:
  /// **'El fichero de recuperación solo sirve en un móvil sin lista. No se ha usado.'**
  String get recoveryFileProblemHasFamilyBody;

  /// Botón de Ajustes que comprueba un fichero de recuperación ya guardado.
  ///
  /// In es, this message translates to:
  /// **'Comprobar un fichero'**
  String get recoveryCheckFileAction;

  /// Título de la pantalla Comprobar un fichero.
  ///
  /// In es, this message translates to:
  /// **'Comprobar un fichero'**
  String get recoveryCheckFileTitle;

  /// Explicación de la pantalla Comprobar un fichero.
  ///
  /// In es, this message translates to:
  /// **'Elige el fichero de recuperación que guardaste. La app comprobará si contiene el código de este móvil. No se guarda ni se envía nada.'**
  String get recoveryCheckFileBody;

  /// Botón que abre el selector de ficheros del sistema para elegir un fichero de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Elegir fichero'**
  String get recoveryFilePick;

  /// Título del paso que pide la contraseña de un fichero.
  ///
  /// In es, this message translates to:
  /// **'Contraseña del fichero'**
  String get recoveryFilePasswordTitle;

  /// Explicación del paso que pide la contraseña de un fichero protegido.
  ///
  /// In es, this message translates to:
  /// **'Este fichero está protegido. Escribe la contraseña que pusiste al guardarlo.'**
  String get recoveryFilePasswordOpenBody;

  /// Botón que abre el fichero con la contraseña escrita.
  ///
  /// In es, this message translates to:
  /// **'Abrir el fichero'**
  String get recoveryFileOpen;

  /// Título mientras se comprueba un fichero.
  ///
  /// In es, this message translates to:
  /// **'Comprobando el fichero…'**
  String get recoveryFileCheckingTitle;

  /// Texto mientras se comprueba un fichero.
  ///
  /// In es, this message translates to:
  /// **'Un momento.'**
  String get recoveryFileCheckingBody;

  /// Título cuando un fichero abre el código vigente.
  ///
  /// In es, this message translates to:
  /// **'Código comprobado'**
  String get recoveryCheckFileOkTitle;

  /// Texto cuando un fichero abre el código vigente.
  ///
  /// In es, this message translates to:
  /// **'El fichero contiene el código de este móvil. Si pierdes el móvil, podrás usar el fichero para recuperar la lista.'**
  String get recoveryCheckFileOkBody;

  /// Botón de la bienvenida para recuperar la lista con un fichero de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Usar el fichero de recuperación'**
  String get obRecoverWithFile;

  /// Título de la pantalla de recuperar con un fichero.
  ///
  /// In es, this message translates to:
  /// **'Recuperar con un fichero'**
  String get recoverFileTitle;

  /// Explicación de la pantalla de recuperar con un fichero.
  ///
  /// In es, this message translates to:
  /// **'Elige el fichero de recuperación que guardaste al crear el código. Termina en .gifthuddle.'**
  String get recoverFileBody;

  /// Aviso cuando la app se abrió con un fichero de recuperación desde Archivos u otra app.
  ///
  /// In es, this message translates to:
  /// **'Has abierto un fichero de recuperación.'**
  String get recoverFileReceived;

  /// Título de la confirmación antes de recuperar con un fichero.
  ///
  /// In es, this message translates to:
  /// **'¿Recuperar con este fichero?'**
  String get recoverFileConfirmTitle;

  /// Texto de la confirmación antes de recuperar con un fichero.
  ///
  /// In es, this message translates to:
  /// **'Este móvil recuperará la lista y ocupará en el grupo el lugar del móvil que guardó el código. Continúa solo si el fichero es tuyo.'**
  String get recoverFileConfirmBody;

  /// Botón para elegir otro fichero de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Elegir otro fichero'**
  String get recoverFileOther;

  /// Título del aviso cuando llega un segundo fichero de recuperación mientras se usa uno.
  ///
  /// In es, this message translates to:
  /// **'¿Cambiar de fichero?'**
  String get recoverFileWaitingTitle;

  /// Pregunta cuando llega un segundo fichero de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Ha llegado un nuevo fichero de recuperación mientras usabas otro.'**
  String get recoverFileWaitingBody;

  /// Botón para cambiar al fichero recién llegado.
  ///
  /// In es, this message translates to:
  /// **'Usar el nuevo'**
  String get recoverFileWaitingSwitch;

  /// Botón para seguir con el fichero de antes.
  ///
  /// In es, this message translates to:
  /// **'Seguir con el actual'**
  String get recoverFileWaitingKeep;

  /// Título del error cuando cambió la persona de «Yo» (o hay una invalidación pendiente) y el código ya no vale.
  ///
  /// In es, this message translates to:
  /// **'El código ya no vale para la persona elegida'**
  String get recoveryProblemPersonTitle;

  /// Explicación del error de código que ya no es el de la persona actual.
  ///
  /// In es, this message translates to:
  /// **'Ha cambiado la persona elegida en «Este móvil es de» o hay un cambio pendiente. Crea un código nuevo y guárdalo.'**
  String get recoveryProblemPersonBody;

  /// Error al leer la familia local antes de abrir un fichero recibido.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido leer la lista de este móvil'**
  String get recoveryFileProblemStorageTitle;

  /// Conserva el fichero y pide reintentar sin asumir que el móvil esté vacío.
  ///
  /// In es, this message translates to:
  /// **'El fichero sigue pendiente de abrir. La app necesita comprobar si ya hay una lista en este móvil. Inténtalo de nuevo.'**
  String get recoveryFileProblemStorageBody;

  /// No description provided for @cameraRestricted.
  ///
  /// In es, this message translates to:
  /// **'Este móvil tiene restringido el acceso a la cámara. Si usas Tiempo de uso, revisa Ajustes > Tiempo de uso > Restricciones de contenido y privacidad.'**
  String get cameraRestricted;

  /// Botón de la bienvenida y título de su hoja: unirse a la lista de otro móvil.
  ///
  /// In es, this message translates to:
  /// **'Unirme a un grupo'**
  String get obJoinFamily;

  /// Frase bajo el título de la hoja «Unirme a una familia».
  ///
  /// In es, this message translates to:
  /// **'Elige cómo conectarte con el móvil que ya tiene la lista.'**
  String get obJoinFamilyHint;

  /// Frase de la opción del QR en la hoja «Unirme a una familia».
  ///
  /// In es, this message translates to:
  /// **'Si tienes el otro móvil a mano, escanea su código QR.'**
  String get obJoinQrHint;

  /// Frase de la opción del enlace en la hoja «Unirme a una familia».
  ///
  /// In es, this message translates to:
  /// **'Si el otro móvil está lejos, pega el enlace que te han enviado.'**
  String get obJoinLinkHint;

  /// Botón de la bienvenida y título de su hoja: recuperar la lista desde una copia.
  ///
  /// In es, this message translates to:
  /// **'Recuperar una lista'**
  String get obRestoreBackup;

  /// Frase bajo el título de la hoja «Restaurar una copia».
  ///
  /// In es, this message translates to:
  /// **'Elige cómo recuperar la lista.'**
  String get obRestoreBackupHint;

  /// Frase de la opción del código de recuperación en la hoja «Restaurar una copia».
  ///
  /// In es, this message translates to:
  /// **'Escribe las 24 palabras que guardaste.'**
  String get obRestoreCodeHint;

  /// Frase de la opción del fichero en la hoja «Restaurar una copia».
  ///
  /// In es, this message translates to:
  /// **'Abre el fichero de recuperación que guardaste.'**
  String get obRestoreFileHint;

  /// Cabecera de la sección del selector de quién regala con las personas de la familia que aún no son quién regala.
  ///
  /// In es, this message translates to:
  /// **'Personas'**
  String get giverPeopleSection;

  /// Frase bajo una persona del selector de quién regala en un regalo secreto: hay que añadirla antes como quién regala.
  ///
  /// In es, this message translates to:
  /// **'Primero se añade a quienes regalan'**
  String get giverPeopleHintAdd;

  /// Frase bajo una persona del selector cuya entrada de quién regala estaba archivada.
  ///
  /// In es, this message translates to:
  /// **'Volverá a la lista de quienes regalan'**
  String get giverPeopleHintRecover;

  /// Título del paso previo en un regalo secreto.
  ///
  /// In es, this message translates to:
  /// **'¿Añadir a {name} a la lista de quienes regalan?'**
  String giverPersonAddTitle(String name);

  /// Texto del paso previo: explica por qué hay que añadir a la persona como quién regala antes de elegirla en un regalo secreto.
  ///
  /// In es, this message translates to:
  /// **'Este regalo es una sorpresa. Primero, añade a {name} a la lista de quienes regalan. Todo el grupo verá su nombre en esa lista, sin ninguna referencia al regalo. Después podrás elegir a {name} aquí.'**
  String giverPersonAddBody(String name);

  /// Botón del paso previo: añade a la persona como quién regala para toda la familia.
  ///
  /// In es, this message translates to:
  /// **'Añadir a {name}'**
  String giverPersonAddConfirm(String name);

  /// Aviso cuando falla el alta de una persona como quién regala.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido añadir a {name} a la lista de quienes regalan. Inténtalo de nuevo.'**
  String giverPersonAddFailed(String name);

  /// Aviso cuando el editor se cierra solo porque el regalo ya no está autorizado en este móvil (otro móvil lo movió a una persona protegida, por ejemplo).
  ///
  /// In es, this message translates to:
  /// **'Este regalo ya no se puede ver en este móvil.'**
  String get giftNoLongerVisible;

  /// Primera frase del diálogo de eliminar a quien regala: nombra lo que se elimina.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, =1{Se elimina {names}.} other{Se eliminan estos {count} nombres: {names}.}}'**
  String deleteGiverRows(int count, String names);

  /// Títulos de los regalos que se quedan sin quién regala; más indica cuántos no caben en la lista.
  ///
  /// In es, this message translates to:
  /// **'{more, plural, =0{Afecta a: {titles}.} other{Afecta a: {titles} y {more} más.}}'**
  String deleteGiverGiftTitles(String titles, int more);

  /// Consecuencia de eliminar a quien regala si está enlazado a una persona.
  ///
  /// In es, this message translates to:
  /// **'{name} seguirá en «Personas». Solo se eliminará de «Quién regala».'**
  String deleteGiverLinkedNote(String name);

  /// Primera frase del diálogo de eliminar cuando lo que se elimina cambió (otro móvil) y se pide confirmar de nuevo.
  ///
  /// In es, this message translates to:
  /// **'La lista ha cambiado. Antes de confirmar, revisa qué se eliminará.'**
  String get deleteImpactChanged;

  /// Consecuencia de eliminar a una persona que también es quién regala en algunos regalos.
  ///
  /// In es, this message translates to:
  /// **'Su nombre seguirá en «Quién regala» en los regalos que hace a otras personas.'**
  String get deletePersonLinkedGiver;

  /// Título del aviso al intentar eliminar o archivar a la persona de este móvil.
  ///
  /// In es, this message translates to:
  /// **'Este móvil es de {name}'**
  String devicePersonBlockedThisTitle(String name);

  /// Texto del aviso al intentar eliminar o archivar a la persona de este móvil.
  ///
  /// In es, this message translates to:
  /// **'Para eliminar o archivar a {name}, ve a Ajustes y elige primero a otra persona en «Este móvil es de».'**
  String devicePersonBlockedThisBody(String name);

  /// Título del aviso al intentar eliminar o archivar a la persona dueña de otro dispositivo de la familia.
  ///
  /// In es, this message translates to:
  /// **'{name} tiene un dispositivo conectado'**
  String devicePersonBlockedOtherTitle(String name);

  /// Texto del aviso al intentar eliminar o archivar a la persona dueña de otro dispositivo de la familia.
  ///
  /// In es, this message translates to:
  /// **'{name} tiene un dispositivo conectado al grupo, así que no se puede eliminar ni archivar desde aquí.'**
  String devicePersonBlockedOtherBody(String name);

  /// Línea bajo quién regala en Ajustes cuando está enlazado a una persona.
  ///
  /// In es, this message translates to:
  /// **'Enlazado a una persona: su nombre y color se cambian en Personas.'**
  String get giverLinkedLine;

  /// Frase bajo el nombre (no editable) de quién regala enlazado a una persona.
  ///
  /// In es, this message translates to:
  /// **'El nombre y el color son los de {name}. Cámbialos en Personas.'**
  String giverLinkedNameHint(String name);

  /// Fila de la hoja de quién regala y título de la hoja que elige la persona.
  ///
  /// In es, this message translates to:
  /// **'Enlazar con una persona'**
  String get giverLinkLabel;

  /// Frase bajo la fila de enlazar quién regala con una persona.
  ///
  /// In es, this message translates to:
  /// **'Su nombre y color pasarán a ser los de la persona.'**
  String get giverLinkHint;

  /// Frase bajo una persona de la hoja de enlazar que ya tiene su propio quién regala.
  ///
  /// In es, this message translates to:
  /// **'Ya regala. Las dos columnas de Reparto se unirán en una.'**
  String get giverLinkExistingHint;

  /// Título de la confirmación de enlazar quién regala con una persona.
  ///
  /// In es, this message translates to:
  /// **'¿Enlazar con {name}?'**
  String giverLinkConfirmTitle(String name);

  /// Texto de la confirmación de enlazar quién regala con una persona.
  ///
  /// In es, this message translates to:
  /// **'«{giver}» usará el nombre y el color de {name}. Si los cambias en la ficha de {name} en Personas, también cambiarán aquí. Se conservarán los regalos.'**
  String giverLinkConfirmBody(String giver, String name);

  /// Botón que confirma enlazar quién regala con una persona.
  ///
  /// In es, this message translates to:
  /// **'Enlazar'**
  String get giverLinkConfirm;

  /// Fila de la hoja de quién regala enlazado a una persona.
  ///
  /// In es, this message translates to:
  /// **'Desenlazar de la persona'**
  String get giverUnlinkLabel;

  /// Título de la confirmación de desenlazar quién regala.
  ///
  /// In es, this message translates to:
  /// **'¿Desenlazar de {name}?'**
  String giverUnlinkConfirmTitle(String name);

  /// Texto de la confirmación de desenlazar quién regala.
  ///
  /// In es, this message translates to:
  /// **'Seguirá en la lista de quienes regalan con su nombre, su color y sus regalos actuales. Los cambios que hagas en la ficha de {name} ya no se aplicarán aquí.'**
  String giverUnlinkConfirmBody(String name);

  /// Botón que confirma desenlazar quién regala.
  ///
  /// In es, this message translates to:
  /// **'Desenlazar'**
  String get giverUnlinkConfirm;

  /// Aviso cuando falla enlazar o desenlazar quién regala.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido cambiar el enlace. Inténtalo de nuevo.'**
  String get giverLinkError;

  /// Aviso cuando un cambio de un regalo se rechaza porque el regalo no está a la vista.
  ///
  /// In es, this message translates to:
  /// **'No se ha guardado: este regalo ya no está disponible en este móvil.'**
  String get giftWriteGiftUnavailable;

  /// Aviso cuando se rechaza un cambio porque la persona que recibe el regalo ya no existe.
  ///
  /// In es, this message translates to:
  /// **'No se ha guardado: la persona que iba a recibir el regalo ya no está en la lista.'**
  String get giftWriteRecipientGone;

  /// Aviso cuando quien regala y quien recibe serían la misma persona.
  ///
  /// In es, this message translates to:
  /// **'No se ha guardado: quien regala no puede ser quien recibe el regalo.'**
  String get giftWriteInvalidPair;

  /// Aviso cuando quien regala se eliminó mientras tanto.
  ///
  /// In es, this message translates to:
  /// **'No se ha guardado: quien regala ya no está en la lista.'**
  String get giftWriteGiverGone;

  /// Aviso cuando quien regala se archivó mientras tanto.
  ///
  /// In es, this message translates to:
  /// **'No se ha guardado: quien regala está archivado.'**
  String get giftWriteGiverArchived;

  /// Aviso cuando la persona elegida como quien regala se eliminó mientras tanto.
  ///
  /// In es, this message translates to:
  /// **'No se ha guardado: esa persona ya no está en la lista.'**
  String get giftWritePersonGone;

  /// Aviso cuando la persona elegida como quien regala se archivó mientras tanto.
  ///
  /// In es, this message translates to:
  /// **'No se ha guardado: esa persona está archivada.'**
  String get giftWritePersonArchived;

  /// Aviso al desenlazar quién regala cuando otro móvil ya lo había cambiado.
  ///
  /// In es, this message translates to:
  /// **'Ya no estaba enlazado a {name}.'**
  String giverUnlinkStale(String name);

  /// Aviso cuando el diálogo de eliminar se cierra porque no se pudo recalcular lo que se elimina.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido comprobar qué se eliminaría. Inténtalo de nuevo.'**
  String get deleteImpactUnavailable;

  /// Texto del diálogo de eliminar mientras se recalcula lo que se elimina: no enseña títulos ni recuentos.
  ///
  /// In es, this message translates to:
  /// **'Comprobando lo que se elimina…'**
  String get deleteImpactChecking;

  /// Título del paso en que quien invita elige la persona del móvil nuevo.
  ///
  /// In es, this message translates to:
  /// **'¿Para quién es el móvil nuevo?'**
  String get inviteForTitle;

  /// Explicación del paso de elegir la persona del móvil nuevo.
  ///
  /// In es, this message translates to:
  /// **'Elige a la persona que lo va a usar. En su móvil no se verá ningún regalo para ella.'**
  String get inviteForBody;

  /// Aviso cuando el móvil que invita no tiene persona.
  ///
  /// In es, this message translates to:
  /// **'Antes de conectar otro dispositivo, di de quién es este móvil.'**
  String get inviteForNeedsSelf;

  /// Aviso al elegir una persona que aún no tenía los regalos en secreto.
  ///
  /// In es, this message translates to:
  /// **'Los regalos para {name} pasan a estar en secreto: dejarán de verse en su móvil.'**
  String inviteForSecretNotice(String name);

  /// Línea en la comparación del código cuando quien invita eligió la persona.
  ///
  /// In es, this message translates to:
  /// **'Vas a conectar el móvil de {name}.'**
  String pairingV2HostCompareFor(String name);

  /// Antes de dar acceso: qué verá y podrá cambiar el otro móvil.
  ///
  /// In es, this message translates to:
  /// **'Podrá ver y cambiar los regalos para las demás personas, con sus precios. Los regalos para {name} no se verán en su móvil.'**
  String pairingV2Access(String name);

  /// Antes de dar acceso a un móvil que no es de nadie de la lista.
  ///
  /// In es, this message translates to:
  /// **'Podrá ver y cambiar toda la lista, con los regalos para cada persona y sus precios.'**
  String get pairingV2AccessAll;

  /// Pista en la espera del anfitrión.
  ///
  /// In es, this message translates to:
  /// **'Si el otro móvil da un error, actualiza Gift Huddle en ese móvil y vuelve a empezar.'**
  String get pairingV2HostUpdateHint;

  /// Fallo al aprobar porque no se pudo activar la protección.
  ///
  /// In es, this message translates to:
  /// **'No se han podido poner en secreto los regalos para {name}, así que el móvil no se ha conectado. Ese móvil ha quedado quitado y puede que tenga que volver a conectarse. Este móvil sigue ocultando los regalos de su persona. Sincroniza e inténtalo de nuevo.'**
  String pairingV2ProtectFailed(String name);

  /// Texto fijo en el móvil que entra: no elige persona.
  ///
  /// In es, this message translates to:
  /// **'Quien te invita ha elegido quién eres en este móvil. Lo verás al entrar.'**
  String get pairingV2GuestAssigned;

  /// Hoja final del móvil que entra con persona.
  ///
  /// In es, this message translates to:
  /// **'Ya estás en el grupo. Entras como {name}: en este móvil no verás los regalos para {name}.'**
  String pairingV2GuestDoneFor(String name);

  /// Línea del bloque propio en el móvil de esa persona.
  ///
  /// In es, this message translates to:
  /// **'En este móvil no se ven los regalos para {name}. Solo otra persona del grupo puede cambiarlo, desde su móvil.'**
  String ownGiftsHiddenBody(String name);

  /// Motivo de la protección automática en la hoja «Regalos en secreto».
  ///
  /// In es, this message translates to:
  /// **'Activos porque {name} tiene un móvil conectado.'**
  String protectionAutoReason(String name);

  /// Aviso al desactivar la protección de alguien con móvil.
  ///
  /// In es, this message translates to:
  /// **'{name} tiene un móvil conectado: en él sus regalos seguirán sin verse. La app también los ocultará en su web.'**
  String protectionDeactivateHasDevice(String name);

  /// Aviso al quedarse solo.
  ///
  /// In es, this message translates to:
  /// **'Este móvil ya no está conectado a ningún otro. La app sigue ocultando las sorpresas para {name}.'**
  String ownGiftsAloneNotice(String name);

  /// Título de la pregunta antes de invitar a otro dispositivo cuando este móvil no tiene persona.
  ///
  /// In es, this message translates to:
  /// **'¿Quién eres?'**
  String get whoAreYouTitle;

  /// Explicación de «¿Quién eres?».
  ///
  /// In es, this message translates to:
  /// **'Antes de conectar otro dispositivo, di de quién es este móvil. En él no se verá ningún regalo para esa persona.'**
  String get whoAreYouBody;

  /// Opción que da de alta a la persona con su nombre.
  ///
  /// In es, this message translates to:
  /// **'No estoy en la lista'**
  String get whoAreYouNotOnList;

  /// Campo del nombre en «No estoy en la lista».
  ///
  /// In es, this message translates to:
  /// **'Tu nombre'**
  String get whoAreYouNameLabel;

  /// Opción para quien regala y no recibe.
  ///
  /// In es, this message translates to:
  /// **'Nadie'**
  String get whoAreYouNobody;

  /// Título del aviso al escribir, en «No está en la lista», el nombre de alguien que ya existe.
  ///
  /// In es, this message translates to:
  /// **'Ya hay alguien llamado {name} en la lista'**
  String personSameNameTitle(String name);

  /// Botón del aviso: se da de alta otra persona con el mismo nombre.
  ///
  /// In es, this message translates to:
  /// **'Es otra persona'**
  String get personSameNameOther;

  /// Cuerpo del aviso cuando quien se une escribe el nombre de alguien que ya existe.
  ///
  /// In es, this message translates to:
  /// **'¿Eres tú? Si eliges «Es otra persona», se añade otra con el mismo nombre.'**
  String get whoAreYouSameNameBody;

  /// Botón del aviso: este móvil es de la persona que ya existe.
  ///
  /// In es, this message translates to:
  /// **'Soy yo'**
  String get whoAreYouSameNameYes;

  /// Cuerpo del aviso cuando quien invita escribe el nombre de alguien que ya existe.
  ///
  /// In es, this message translates to:
  /// **'¿Es esa persona? Si eliges «Es otra persona», se añade otra con el mismo nombre.'**
  String get inviteForSameNameBody;

  /// Botón del aviso: el móvil nuevo es de la persona que ya existe.
  ///
  /// In es, this message translates to:
  /// **'Es esa persona'**
  String get inviteForSameNameYes;

  /// Aclaración bajo «Nadie».
  ///
  /// In es, this message translates to:
  /// **'Para quien regala y no recibe regalos.'**
  String get whoAreYouNobodyHint;

  /// Opción del anfitrión que da de alta a la persona del móvil nuevo.
  ///
  /// In es, this message translates to:
  /// **'No está en la lista'**
  String get inviteForNotOnList;

  /// Opción del anfitrión para alguien que regala y no recibe.
  ///
  /// In es, this message translates to:
  /// **'Nadie: solo regala'**
  String get inviteForNobody;

  /// Campo del nombre de la persona nueva al invitar.
  ///
  /// In es, this message translates to:
  /// **'Nombre'**
  String get inviteForNameLabel;

  /// Etiqueta en Personas de alguien que no recibe regalos.
  ///
  /// In es, this message translates to:
  /// **'Solo regala'**
  String get personNoGiftsLabel;

  /// Título de la pantalla del código tras leer el QR desde la bienvenida.
  ///
  /// In es, this message translates to:
  /// **'Conectar este móvil'**
  String get joinQrPairingTitle;

  /// Web (1.0.6): puede ver los regalos en secreto de esa persona, pero este cambio se hace desde el móvil.
  ///
  /// In es, this message translates to:
  /// **'Los regalos en secreto de {name} se cambian desde tu móvil.'**
  String protectionReason_webUseMobile(String name);

  /// Web (1.0.6): marca corta de un regalo en secreto cambiado en la web que el móvil de su persona aún no ha recogido (el texto largo es webSecretsPendingLong).
  ///
  /// In es, this message translates to:
  /// **'Pendiente'**
  String get webSecretsPending;

  /// Web (1.0.6): ningún móvil de su persona la verifica.
  ///
  /// In es, this message translates to:
  /// **'Para ver los regalos en secreto, vuelve a conectar este ordenador desde tu móvil.'**
  String get webSecretsReconnect;

  /// Web (1.0.6): su móvil aún no le ha dado las claves.
  ///
  /// In es, this message translates to:
  /// **'Abre la app en tu móvil para ver aquí los regalos en secreto. Si no aparecen, actualiza la app del móvil.'**
  String get webSecretsWaitingPhone;

  /// Web (1.0.6): aviso al ver regalos en secreto.
  ///
  /// In es, this message translates to:
  /// **'Con los regalos en secreto a la vista, la web se bloquea a los 5 minutos sin uso. No la dejes abierta en un ordenador que comparte la familia.'**
  String get webSecretsSharedComputer;

  /// Web (1.0.6): aviso antes de olvidar el ordenador con cambios sin recoger.
  ///
  /// In es, this message translates to:
  /// **'Tus cambios aún no se han confirmado en la lista del grupo. Si olvidas este ordenador, puedes perderlos.'**
  String get webForgetPendingSecrets;

  /// Web (1.0.6): aviso de cambios en regalos en secreto que se han descartado porque ya no se podían aplicar.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{Se ha descartado {count} cambio en un regalo en secreto: ya no se puede aplicar (el regalo ya no existe, ha pasado a otra persona o es demasiado largo).} other{Se han descartado {count} cambios en regalos en secreto: ya no se pueden aplicar (los regalos ya no existen, han pasado a otra persona o son demasiado largos).}}'**
  String webSecretsDropped(int count);

  /// Título del aviso que sale una vez en el móvil de una persona cuando sus regalos dejan de verse (o vuelven a poder verse).
  ///
  /// In es, this message translates to:
  /// **'Regalos para {name}'**
  String ownGiftsNoticeTitle(String name);

  /// Aviso al aprobar una web desde el móvil (B9, ADR 0009): al avalarla, ve y edita los regalos en secreto de los demás.
  ///
  /// In es, this message translates to:
  /// **'Ese ordenador abrirá la lista completa, como tu móvil: podrá ver y cambiar los regalos en secreto de los demás, y la app le ocultará los tuyos. Confírmalo solo si lo conectaste tú.'**
  String get webApproveSecretsNotice;

  /// Web (1.0.6): el servidor aún no acepta el buzón de cambios de esas personas; se reintenta.
  ///
  /// In es, this message translates to:
  /// **'Los cambios en regalos en secreto para {names} no se han podido enviar todavía. Se vuelve a intentar solo.'**
  String webSecretsHeld(String names);

  /// Web (1.0.6): texto largo de la marca «Pendiente»: ayuda y lector de pantalla.
  ///
  /// In es, this message translates to:
  /// **'Pendiente de tu móvil'**
  String get webSecretsPendingLong;

  /// Etiqueta del botón de la lupa de Personas que despliega el buscador de regalos.
  ///
  /// In es, this message translates to:
  /// **'Buscar regalos'**
  String get giftSearchOpen;

  /// Aviso en el anfitrión cuando el móvil que quiere entrar tiene la 1.0.5 y no entiende que se elija su persona.
  ///
  /// In es, this message translates to:
  /// **'El otro móvil necesita actualizar Gift Huddle para unirse.'**
  String get pairingV2GuestOutdated;

  /// Fallo al aprobar un móvil que no es de protección (B8, ADR 0009).
  ///
  /// In es, this message translates to:
  /// **'No se ha podido dar acceso al otro móvil. Ha quedado quitado y puede que tenga que volver a conectarse. Este móvil sigue ocultando los regalos de su persona.'**
  String get pairingV2ApproveFailed;

  /// Frase del bloque «Regalos en secreto» en la web: este ordenador no muestra esos regalos.
  ///
  /// In es, this message translates to:
  /// **'Este ordenador no los muestra.'**
  String get secretBlockNoteWeb;

  /// Línea del bloque propio y aviso de una vez en la web cuando el ordenador es de esa persona.
  ///
  /// In es, this message translates to:
  /// **'En este ordenador no se ven los regalos para {name}. Solo otra persona del grupo puede cambiarlo, desde su móvil.'**
  String ownGiftsHiddenBodyWeb(String name);

  /// Aviso al quedar el ordenador sin móviles conectados. La app sigue ocultando las sorpresas de su persona.
  ///
  /// In es, this message translates to:
  /// **'Este ordenador ya no está conectado a ningún móvil del grupo. La app sigue ocultando las sorpresas para {name}.'**
  String ownGiftsAloneNoticeWeb(String name);

  /// Línea bajo el nombre en Ajustes › Personas en la web: la persona es la de este ordenador, por eso Archivar y Eliminar están desactivados.
  ///
  /// In es, this message translates to:
  /// **'Es la persona de este ordenador.'**
  String get manageLockedThisDeviceWeb;

  /// Título del aviso en la web al intentar eliminar o archivar a la persona de este ordenador.
  ///
  /// In es, this message translates to:
  /// **'Este ordenador es de {name}'**
  String devicePersonBlockedThisTitleWeb(String name);

  /// Texto del aviso en la web al intentar eliminar o archivar a la persona de este ordenador. En la web no se elige de quién es el ordenador en Ajustes.
  ///
  /// In es, this message translates to:
  /// **'{name} es la persona de este ordenador, así que no se puede eliminar ni archivar desde aquí.'**
  String devicePersonBlockedThisBodyWeb(String name);

  /// Aviso en la web cuando el regalo o su persona se eliminaron en otro dispositivo.
  ///
  /// In es, this message translates to:
  /// **'No se ha guardado: este regalo ya no está disponible en este ordenador.'**
  String get giftNotSavedWeb;

  /// Error en la web al guardar un regalo que ya no está disponible en este ordenador.
  ///
  /// In es, this message translates to:
  /// **'No se ha guardado: este regalo ya no está disponible en este ordenador.'**
  String get giftWriteGiftUnavailableWeb;

  /// Aviso en la web cuando el regalo abierto deja de poder verse en este ordenador.
  ///
  /// In es, this message translates to:
  /// **'Este regalo ya no se puede ver en este ordenador.'**
  String get giftNoLongerVisibleWeb;

  /// Segunda línea del diálogo cuando un editor con cambios sin guardar se cierra solo porque el regalo ya no se puede ver. No dice por qué ni para quién es.
  ///
  /// In es, this message translates to:
  /// **'Lo que habías cambiado no se ha guardado.'**
  String get giftUnsavedLost;

  /// Aviso del editor en la web cuando la persona elegida es la de este ordenador y está protegida.
  ///
  /// In es, this message translates to:
  /// **'Con la protección activa, no puedes añadir ni ver regalos para ti en este ordenador. Pide a otra persona del grupo que apunte el regalo.'**
  String get giftOwnRequestRestrictedWeb;

  /// Frase de privacidad de Acerca de en la web.
  ///
  /// In es, this message translates to:
  /// **'Sin cuentas ni publicidad. La lista solo sale de este ordenador para sincronizarse con los móviles de tu grupo, y siempre va cifrada.'**
  String get aboutPrivacyWeb;

  /// Etiqueta pequeña de una fila que es un deseo.
  ///
  /// In es, this message translates to:
  /// **'Deseo'**
  String get wishTag;

  /// Subrótulo, dentro de una ocasión con muchos deseos, del bloque de los que nadie ha cogido; a su lado va cuántos son.
  ///
  /// In es, this message translates to:
  /// **'Deseos sin coger'**
  String get wishFreeHeading;

  /// Título del bloque fijo de la propia persona; sin cifras, fechas ni ocasión.
  ///
  /// In es, this message translates to:
  /// **'Sorpresas'**
  String get surprisesTitle;

  /// Número de deseos de una persona.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, =0{Sin deseos} one{{count} deseo} other{{count} deseos}}'**
  String wishCount(int count);

  /// Botón para apuntar un deseo propio.
  ///
  /// In es, this message translates to:
  /// **'Añadir deseo'**
  String get wishAdd;

  /// Título del editor de un deseo nuevo.
  ///
  /// In es, this message translates to:
  /// **'Nuevo deseo'**
  String get wishEditorNewTitle;

  /// Título del editor de un deseo existente.
  ///
  /// In es, this message translates to:
  /// **'Editar deseo'**
  String get wishEditorEditTitle;

  /// Campo de la descripción de un deseo.
  ///
  /// In es, this message translates to:
  /// **'Descripción'**
  String get wishFieldDescription;

  /// La lista de deseos de la propia persona en un móvil quitado del grupo.
  ///
  /// In es, this message translates to:
  /// **'Deseos ocultos'**
  String get wishHiddenTitle;

  /// Lista de deseos vacía de la propia persona.
  ///
  /// In es, this message translates to:
  /// **'Aún no has apuntado ningún deseo'**
  String get wishEmptyTitle;

  /// Explica qué pasa con un deseo.
  ///
  /// In es, this message translates to:
  /// **'Apunta lo que te gustaría recibir. Tu grupo lo verá, pero tú no sabrás quién lo regala.'**
  String get wishEmptyMessage;

  /// Botón para quitar un deseo propio.
  ///
  /// In es, this message translates to:
  /// **'Quitar de mi lista'**
  String get wishDelete;

  /// Pregunta antes de quitar un deseo.
  ///
  /// In es, this message translates to:
  /// **'¿Quitar «{name}» de tu lista?'**
  String wishDeleteTitle(String name);

  /// Consecuencia de quitar un deseo.
  ///
  /// In es, this message translates to:
  /// **'Se quita de tu lista y de la que ve tu grupo. No se puede deshacer.'**
  String get wishDeleteBody;

  /// Botón que confirma quitar un deseo.
  ///
  /// In es, this message translates to:
  /// **'Quitar'**
  String get wishDeleteConfirm;

  /// Aviso cuando un cambio de un plan queda solo en este móvil.
  ///
  /// In es, this message translates to:
  /// **'Guardado solo en este móvil. Se compartirá cuando haya sitio.'**
  String get wishSavedPending;

  /// Botón para coger un deseo de otra persona.
  ///
  /// In es, this message translates to:
  /// **'Lo regalo yo'**
  String get wishClaim;

  /// Lo que lee el lector de pantalla en el botón de coger un deseo: la acción y el deseo, porque en la lista hay varios iguales.
  ///
  /// In es, this message translates to:
  /// **'Lo regalo yo: {title}'**
  String wishClaimFor(String title);

  /// Aviso al tocar «Lo regalo yo» cuando este móvil aún no está conectado a la familia con la versión nueva.
  ///
  /// In es, this message translates to:
  /// **'Para coger deseos, este móvil tiene que estar conectado al grupo con la versión nueva.'**
  String get wishClaimNeedsFamily;

  /// Acción del aviso anterior: lleva a Móviles de la familia, donde se conecta este móvil.
  ///
  /// In es, this message translates to:
  /// **'Cómo conectarlo'**
  String get wishClaimHowToConnect;

  /// Estado de un deseo disponible.
  ///
  /// In es, this message translates to:
  /// **'Nadie lo ha cogido'**
  String get wishAvailableNote;

  /// Estado de un deseo cogido.
  ///
  /// In es, this message translates to:
  /// **'Lo ha cogido {name}'**
  String wishClaimedBy(String name);

  /// Estado de un deseo cogido por quien mira.
  ///
  /// In es, this message translates to:
  /// **'Lo has cogido tú'**
  String get wishClaimedByYou;

  /// Aviso de dos reservas del mismo deseo.
  ///
  /// In es, this message translates to:
  /// **'Dos personas lo han cogido. Que una lo suelte.'**
  String get wishConflict;

  /// Aviso cuando la persona quitó un deseo que otro había cogido.
  ///
  /// In es, this message translates to:
  /// **'{name} lo quitó de su lista'**
  String wishRemovedFromList(String name);

  /// Título del editor de un deseo cogido.
  ///
  /// In es, this message translates to:
  /// **'Deseo cogido'**
  String get wishPlanTitle;

  /// Explica qué se edita en un deseo cogido.
  ///
  /// In es, this message translates to:
  /// **'El deseo es de {name}. Aquí solo apuntas lo tuyo.'**
  String wishPlanNote(String name);

  /// Aviso en el deseo que ha cogido otra persona: quien mira solo lo ve.
  ///
  /// In es, this message translates to:
  /// **'Solo {name} puede cambiarlo o soltarlo.'**
  String wishPlanReadOnly(String name);

  /// Campo del enlace de compra de un plan.
  ///
  /// In es, this message translates to:
  /// **'Enlace de compra'**
  String get wishFieldPurchaseUrl;

  /// Error del campo del enlace de compra de un plan cuando no es un enlace http o https.
  ///
  /// In es, this message translates to:
  /// **'El enlace de compra no es válido.'**
  String get wishPurchaseUrlInvalid;

  /// Botón para soltar un deseo cogido.
  ///
  /// In es, this message translates to:
  /// **'Soltar'**
  String get wishPlanRelease;

  /// Pregunta antes de soltar un deseo.
  ///
  /// In es, this message translates to:
  /// **'¿Soltar «{name}»?'**
  String wishReleaseTitle(String name);

  /// Consecuencia de soltar un deseo.
  ///
  /// In es, this message translates to:
  /// **'Volverá a estar disponible para otra persona. Lo que apuntaste (quién regala, precios, tienda y notas) se pierde.'**
  String get wishReleaseBody;

  /// Botón para borrar el plan de un deseo que ya no está en la lista.
  ///
  /// In es, this message translates to:
  /// **'Eliminar mi reserva'**
  String get wishPlanDelete;

  /// Pregunta antes de borrar un plan.
  ///
  /// In es, this message translates to:
  /// **'¿Eliminar tu reserva de «{name}»?'**
  String wishPlanDeleteTitle(String name);

  /// Consecuencia de borrar un plan.
  ///
  /// In es, this message translates to:
  /// **'Se elimina lo que apuntaste. No se puede deshacer.'**
  String get wishPlanDeleteBody;

  /// Botón para pasar un plan a sorpresa independiente.
  ///
  /// In es, this message translates to:
  /// **'Convertir en sorpresa'**
  String get wishPlanConvert;

  /// Pista de convertir un plan en sorpresa.
  ///
  /// In es, this message translates to:
  /// **'Pasa a ser un regalo sorpresa, separado del deseo.'**
  String get wishPlanConvertHint;

  /// Pregunta antes de convertir un plan en sorpresa.
  ///
  /// In es, this message translates to:
  /// **'¿Convertir «{name}» en sorpresa?'**
  String wishConvertTitle(String name);

  /// Consecuencia de convertir un plan en sorpresa.
  ///
  /// In es, this message translates to:
  /// **'El deseo de la lista vuelve a estar disponible para otras personas.'**
  String get wishConvertBody;

  /// Botón que confirma convertir un plan en sorpresa.
  ///
  /// In es, this message translates to:
  /// **'Convertir'**
  String get wishConvertConfirm;

  /// Aviso tras coger un deseo.
  ///
  /// In es, this message translates to:
  /// **'Has cogido «{name}»'**
  String wishClaimedNotice(String name);

  /// Aviso tras soltar un deseo.
  ///
  /// In es, this message translates to:
  /// **'Lo has soltado'**
  String get wishReleasedNotice;

  /// Aviso tras convertir un plan en sorpresa.
  ///
  /// In es, this message translates to:
  /// **'Ahora es una sorpresa'**
  String get wishConvertedNotice;

  /// Aviso tras borrar un plan.
  ///
  /// In es, this message translates to:
  /// **'Reserva eliminada'**
  String get wishPlanDeletedNotice;

  /// Interruptor del editor: el regalo es un deseo que la persona ve.
  ///
  /// In es, this message translates to:
  /// **'Visible para {name}'**
  String giftVisibleSwitch(String name);

  /// Pista del interruptor «Visible para».
  ///
  /// In es, this message translates to:
  /// **'Al activarlo, {name} lo verá como un deseo de su lista y podrá editarlo o quitarlo.'**
  String giftVisibleHint(String name);

  /// Motivo bajo la opción «Es una sorpresa» apagada del editor cuando el bloque de la persona está cerrado y solo cabe un deseo visible.
  ///
  /// In es, this message translates to:
  /// **'Desde este móvil no se puede guardar una sorpresa para {name}: solo un deseo visible.'**
  String giftVisibleNoSurprise(String name);

  /// Botón de la ficha de una persona cuyo bloque está cerrado: abre el formulario de un deseo visible para ella.
  ///
  /// In es, this message translates to:
  /// **'Sugerir un deseo'**
  String get wishSuggest;

  /// Error: tope de deseos.
  ///
  /// In es, this message translates to:
  /// **'Ya hay 200 deseos en esta lista. Quita alguno para añadir otro.'**
  String get wishProblemCap;

  /// Error: deseo demasiado grande.
  ///
  /// In es, this message translates to:
  /// **'Es demasiado largo. Acorta el título o la descripción.'**
  String get wishProblemTooLarge;

  /// Error: campo no válido.
  ///
  /// In es, this message translates to:
  /// **'Revisa lo escrito: falta el título o algún dato no vale.'**
  String get wishProblemInvalid;

  /// Error: no es el dueño del deseo.
  ///
  /// In es, this message translates to:
  /// **'Solo la persona del deseo puede cambiarlo o quitarlo.'**
  String get wishProblemNotOwner;

  /// Error: el deseo ya no existe.
  ///
  /// In es, this message translates to:
  /// **'Este deseo ya no está en la lista.'**
  String get wishProblemGone;

  /// Error: deseo ya cogido.
  ///
  /// In es, this message translates to:
  /// **'Otra persona ya lo ha cogido.'**
  String get wishProblemClaimed;

  /// Error: dispositivo pendiente de aprobar.
  ///
  /// In es, this message translates to:
  /// **'Este dispositivo espera la aprobación del grupo. Cuando la tenga, podrás apuntar deseos.'**
  String get wishProblemApproval;

  /// Error: dispositivo sin permiso.
  ///
  /// In es, this message translates to:
  /// **'Este dispositivo no puede apuntar deseos ahora.'**
  String get wishProblemNotAllowed;

  /// Error: la persona no tiene móvil.
  ///
  /// In es, this message translates to:
  /// **'{name} no tiene móvil en el grupo, así que no puede ver deseos.'**
  String wishProblemNoDevice(String name);

  /// Error: bloque de sorpresas no disponible.
  ///
  /// In es, this message translates to:
  /// **'Ahora no se puede abrir la lista de sorpresas de {name}. Sincroniza e inténtalo de nuevo.'**
  String wishProblemBlock(String name);

  /// Error: bloque de sorpresas lleno.
  ///
  /// In es, this message translates to:
  /// **'No cabe más en las sorpresas de {name}.'**
  String wishProblemBlockFull(String name);

  /// Error genérico al guardar un deseo.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido guardar. Inténtalo de nuevo.'**
  String get wishProblemFailed;

  /// Error: algún móvil de la familia aún no entiende los planes de deseos.
  ///
  /// In es, this message translates to:
  /// **'Para coger deseos, todos los móviles del grupo necesitan la última versión.'**
  String get wishProblemDevicesNeedUpdate;

  /// Aviso de la web: cambios de planes de deseos retenidos hasta que los demás móviles se actualicen.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{Un cambio en un deseo cogido espera a que se actualicen los demás móviles del grupo.} other{{count} cambios en deseos cogidos esperan a que se actualicen los demás móviles del grupo.}}'**
  String webPlansHeld(int count);

  /// Título del aviso de privacidad previo al envío con la clave familiar.
  ///
  /// In es, this message translates to:
  /// **'Cómo se guardan las sorpresas'**
  String get surprisesV4NoticeTitle;

  /// Explica qué reciben los dispositivos, qué oculta la app y qué puede leer el servidor, sin indicar si hay sorpresas.
  ///
  /// In es, this message translates to:
  /// **'Los dispositivos de tu grupo recibirán la lista completa, cifrada con la clave del grupo. En tu móvil y en la web, la app ocultará tus sorpresas y los planes de compra de tus deseos. Alguien que modifique la app o lea sus datos internos en un dispositivo del grupo podría verlos. El servidor no puede leer la lista.'**
  String get surprisesV4NoticeBody;

  /// Botón que acepta el aviso de privacidad y permite continuar.
  ///
  /// In es, this message translates to:
  /// **'Aceptar y continuar'**
  String get surprisesV4NoticeAccept;

  /// Enlace del aviso a la explicación completa de privacidad.
  ///
  /// In es, this message translates to:
  /// **'Más información'**
  String get surprisesV4NoticeLearnMore;

  /// Error del aviso de sorpresas cuando no se pudo registrar la aceptación; la hoja sigue abierta.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido guardar. Inténtalo de nuevo.'**
  String get surprisesV4NoticeFailed;

  /// Heading of the first point in the surprise notice sheet (encrypted list).
  ///
  /// In es, this message translates to:
  /// **'Lista cifrada'**
  String get surprisesV4NoticePoint1Title;

  /// Body of the first point in the surprise notice sheet: what family devices receive.
  ///
  /// In es, this message translates to:
  /// **'Los dispositivos de tu grupo reciben la lista completa, cifrada con la clave del grupo.'**
  String get surprisesV4NoticePoint1Body;

  /// Heading of the second point in the surprise notice sheet (what the app hides).
  ///
  /// In es, this message translates to:
  /// **'La app oculta tus sorpresas'**
  String get surprisesV4NoticePoint2Title;

  /// Body of the second point in the surprise notice sheet: what the app hides on the phone and the web.
  ///
  /// In es, this message translates to:
  /// **'En tu móvil y en la web, la app oculta tus sorpresas y los planes de compra de tus deseos.'**
  String get surprisesV4NoticePoint2Body;

  /// Heading of the third point in the surprise notice sheet (risk of a modified app).
  ///
  /// In es, this message translates to:
  /// **'Una app modificada'**
  String get surprisesV4NoticePoint3Title;

  /// Body of the third point in the surprise notice sheet: the risk with a modified app or internal data.
  ///
  /// In es, this message translates to:
  /// **'Alguien que modifique la app o lea sus datos internos en un dispositivo del grupo podría ver tus sorpresas y tus planes de compra.'**
  String get surprisesV4NoticePoint3Body;

  /// Heading of the fourth point in the surprise notice sheet (the server).
  ///
  /// In es, this message translates to:
  /// **'El servidor no la lee'**
  String get surprisesV4NoticePoint4Title;

  /// Body of the fourth point in the surprise notice sheet: the server cannot read the list.
  ///
  /// In es, this message translates to:
  /// **'El servidor no puede leer la lista.'**
  String get surprisesV4NoticePoint4Body;

  /// Fallo del emparejamiento cuando falta aceptar el aviso de sorpresas (RG 4).
  ///
  /// In es, this message translates to:
  /// **'Antes de conectar otro dispositivo hay que leer el aviso sobre cómo se guardan las sorpresas.'**
  String get pairingV2NoticeNeeded;

  /// Botón que vuelve a abrir el aviso de sorpresas desde el emparejamiento.
  ///
  /// In es, this message translates to:
  /// **'Leer el aviso'**
  String get pairingV2NoticeRead;

  /// No description provided for @surprisesV4Capacity.
  ///
  /// In es, this message translates to:
  /// **'No hay espacio en la lista del grupo. Acorta las notas pendientes o libera espacio.'**
  String get surprisesV4Capacity;

  /// Estado de los cambios propios de quien regala, sin indicar qué se ha cambiado ni cuántos cambios hay.
  ///
  /// In es, this message translates to:
  /// **'Tus cambios aún no se han confirmado en la lista del grupo.'**
  String get surprisesV4ChangesUnconfirmed;

  /// Aviso flotante de la web cuando se ha publicado una versión nueva mientras la pestaña seguía abierta.
  ///
  /// In es, this message translates to:
  /// **'Hay una versión nueva de Gift Huddle.'**
  String get webUpdateAvailable;

  /// Botón del aviso de versión nueva de la web: recarga la página con la versión nueva.
  ///
  /// In es, this message translates to:
  /// **'Actualizar'**
  String get webUpdateAction;

  /// Botón del aviso de versión nueva de la web: lo cierra hasta que haya otra versión distinta.
  ///
  /// In es, this message translates to:
  /// **'Luego'**
  String get webUpdateLater;

  /// Lo que lee un lector de pantalla en la etiqueta discreta de la web con la versión que está abierta (por ejemplo «Versión 1.0.7 (48)»). En pantalla solo se ve «1.0.7 (48)».
  ///
  /// In es, this message translates to:
  /// **'Versión {version}'**
  String webVersionLabel(String version);

  /// Línea del aviso de versión nueva de la web cuando «Actualizar» no ha recargado porque hay un editor, una hoja o un diálogo abiertos, o un guardado en curso.
  ///
  /// In es, this message translates to:
  /// **'Cierra lo que estás editando y vuelve a pulsar Actualizar.'**
  String get webUpdateBlocked;

  /// Título de la pregunta de quién eres, al crear la familia y al identificarse en una familia sin aprobaciones.
  ///
  /// In es, this message translates to:
  /// **'¿Quién eres tú?'**
  String get identityWhoTitle;

  /// Explicación de la pregunta de quién eres: por qué se pregunta y que luego no se cambia.
  ///
  /// In es, this message translates to:
  /// **'Elige tu nombre o escríbelo. Los regalos para ti quedan ocultos en este móvil. Después no se podrá cambiar.'**
  String get identityWhoBody;

  /// Opción que da de alta a la persona con el nombre que escribe quien se identifica.
  ///
  /// In es, this message translates to:
  /// **'Escribir mi nombre'**
  String get identityWhoWrite;

  /// Error al guardar quién eres.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido guardar. Inténtalo de nuevo.'**
  String get identityWhoError;

  /// Explicación de la pregunta del anfitrión sobre para quién es el móvil nuevo, en una familia sin aprobaciones.
  ///
  /// In es, this message translates to:
  /// **'Elige quién va a usar ese móvil. En él no se verán los regalos para esa persona y después no se podrá cambiar.'**
  String get identityInviteBody;

  /// Opción del anfitrión que da de alta a la persona del móvil nuevo.
  ///
  /// In es, this message translates to:
  /// **'Persona nueva'**
  String get identityInviteNew;

  /// Nombre de un móvil de la familia en la lista de dispositivos.
  ///
  /// In es, this message translates to:
  /// **'Móvil de {name}'**
  String devicesPhoneOf(String name);

  /// Estado de un móvil conectado que todavía no tiene persona.
  ///
  /// In es, this message translates to:
  /// **'Aún no ha elegido quién es'**
  String get identityPeerNoPerson;

  /// Aclaración bajo «Este móvil es de» cuando la persona ya no se puede cambiar.
  ///
  /// In es, this message translates to:
  /// **'Para cambiarla, sal del grupo y vuelve a unirte.'**
  String get identitySelfFixedHint;

  /// Mensaje de la web mientras comprueba su acceso a la familia.
  ///
  /// In es, this message translates to:
  /// **'Comprobando el acceso de este ordenador…'**
  String get identityWebChecking;

  /// Línea de la web con la persona de su móvil.
  ///
  /// In es, this message translates to:
  /// **'Abierta como {name}'**
  String identityWebOpenAs(String name);

  /// Título de la web cuando el móvil que la emparejó no tiene persona.
  ///
  /// In es, this message translates to:
  /// **'Falta que el móvil elija quién es'**
  String get identityWebNoPersonTitle;

  /// Cuerpo de la web cuando el móvil que la emparejó no tiene persona.
  ///
  /// In es, this message translates to:
  /// **'Abre Gift Huddle en el móvil que emparejó este ordenador y elige tu nombre. Esta web se abrirá sola.'**
  String get identityWebNoPersonBody;

  /// Título de la web cuando se ha quitado su acceso o el de su móvil.
  ///
  /// In es, this message translates to:
  /// **'Se quitó este acceso'**
  String get identityWebRevokedTitle;

  /// Cuerpo de la web cuando se ha quitado su acceso o el de su móvil.
  ///
  /// In es, this message translates to:
  /// **'Este ordenador o el móvil que lo emparejó ya no está en el grupo. Lo que no se subió sigue guardado y cifrado aquí.'**
  String get identityWebRevokedBody;

  /// Título de la web cuando hay que emparejarla otra vez desde el móvil.
  ///
  /// In es, this message translates to:
  /// **'Vuelve a emparejar este ordenador'**
  String get identityWebRePairTitle;

  /// Cuerpo de la web cuando hay que emparejarla otra vez desde el móvil.
  ///
  /// In es, this message translates to:
  /// **'Hay que emparejarlo otra vez desde el móvil. Lo que no se subió sigue guardado y cifrado aquí.'**
  String get identityWebRePairBody;

  /// Estado de una web cuyo móvil ya no está en la familia (sin aprobaciones).
  ///
  /// In es, this message translates to:
  /// **'El móvil de este ordenador ya no está en el grupo. Quítalo si no lo reconoces.'**
  String get identityWebInactiveHint;

  /// Aviso al comparar el número al conectar la web, en una familia sin aprobaciones.
  ///
  /// In es, this message translates to:
  /// **'Ese ordenador se abrirá como {name}, igual que este móvil: no verá los regalos para {name}. Confírmalo solo si lo conectaste tú.'**
  String identityWebConnectNotice(String name);

  /// Frase bajo un dispositivo conectado que aún no ha anunciado el nuevo formato de sorpresas (RG 4): falta abrir o actualizar la app. Solo depende de credenciales y formato, nunca de las sorpresas.
  ///
  /// In es, this message translates to:
  /// **'Conectado · Falta abrir o actualizar'**
  String get devicesFormatPendingHint;

  /// Hoja de un móvil que aún no ha anunciado el nuevo formato de sorpresas: qué hacer en ese móvil. Nunca dice que tenga una versión vieja ni que haya rechazado el aviso.
  ///
  /// In es, this message translates to:
  /// **'Actualiza Gift Huddle si hay una versión nueva y abre la app con conexión a internet. Si aparece el aviso «Cómo se guardan las sorpresas», léelo y pulsa «Aceptar y continuar» si estás de acuerdo. Espera a que termine la sincronización.'**
  String get deviceFormatPendingPhone;

  /// Hoja de una web que aún no ha anunciado el nuevo formato de sorpresas: qué hacer en ese navegador.
  ///
  /// In es, this message translates to:
  /// **'Abre y desbloquea Gift Huddle en este navegador. Si aparece el aviso «Cómo se guardan las sorpresas», léelo y acéptalo si estás de acuerdo. Espera a que termine la sincronización.'**
  String get deviceFormatPendingWeb;

  /// Título del aviso de Móviles de la familia antes del cambio al nuevo formato de sorpresas, cuando otros dispositivos aún no lo han completado.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{Un dispositivo aún no ha completado el cambio} other{{count} dispositivos aún no han completado el cambio}}'**
  String devicesFormatPendingTitle(int count);

  /// Cuerpo del aviso del cambio de formato cuando todos los dispositivos pendientes aparecen marcados en la lista.
  ///
  /// In es, this message translates to:
  /// **'Toca el dispositivo marcado para ver qué hacer.'**
  String get devicesFormatPendingBody;

  /// Cuerpo del aviso del cambio de formato cuando algún dispositivo pendiente no tiene fila marcada en la lista.
  ///
  /// In es, this message translates to:
  /// **'Abre o actualiza Gift Huddle en los demás dispositivos del grupo.'**
  String get devicesFormatPendingBodyUnlisted;

  /// Segunda frase del aviso del cambio de formato, solo si la familia tiene una web conectada.
  ///
  /// In es, this message translates to:
  /// **'Hasta entonces, los cambios en secreto desde la web pasan primero por tu móvil.'**
  String get devicesFormatPendingWebNote;

  /// Título del aviso cuando es este móvil el que aún no ha anunciado el nuevo formato de sorpresas.
  ///
  /// In es, this message translates to:
  /// **'Este móvil aún no ha completado el cambio'**
  String get devicesFormatPendingSelfTitle;

  /// Cuerpo del aviso cuando es este móvil el que falta; el nombre entre comillas es el título del aviso de sorpresas.
  ///
  /// In es, this message translates to:
  /// **'Lee el aviso «Cómo se guardan las sorpresas» y acéptalo si estás de acuerdo.'**
  String get devicesFormatPendingSelfBody;

  /// Botón que abre el aviso «Cómo se guardan las sorpresas» desde Móviles de la familia.
  ///
  /// In es, this message translates to:
  /// **'Leer el aviso'**
  String get devicesFormatPendingRead;

  /// Web: hay cambios en secreto que esperan a pasar por el móvil antes del cambio de formato.
  ///
  /// In es, this message translates to:
  /// **'Abre Gift Huddle en tu móvil para que estos cambios lleguen al grupo.'**
  String get webFormatPendingPhone;

  /// Ocasión, «Pendiente de comprar»: quién compra el regalo, cuando no es la propia casa.
  ///
  /// In es, this message translates to:
  /// **'Quién regala: {name}'**
  String occasionBuyer(String name);

  /// Título del diálogo cuando, al guardar la ficha de una persona o de quien regala, ya se había eliminado desde otro sitio.
  ///
  /// In es, this message translates to:
  /// **'«{name}» ya no está en la lista'**
  String recordGoneTitle(String name);

  /// A code change waiting for the new words to be confirmed.
  ///
  /// In es, this message translates to:
  /// **'Falta confirmar las palabras nuevas'**
  String get recoveryRotationTitle;

  /// Explains a code change awaiting confirmation.
  ///
  /// In es, this message translates to:
  /// **'Las palabras anteriores siguen valiendo hasta que confirmes las nuevas. Continúa para verlas y comprobarlas.'**
  String get recoveryRotationBody;

  /// Settings row value for a code change awaiting confirmation.
  ///
  /// In es, this message translates to:
  /// **'Cambio sin confirmar'**
  String get recoveryValueRotation;

  /// A cancellation of the recovery code work is in progress.
  ///
  /// In es, this message translates to:
  /// **'Cancelando la preparación…'**
  String get recoveryCancellingTitle;

  /// Body of the cancellation card.
  ///
  /// In es, this message translates to:
  /// **'Si ya tenías un código, sigue valiendo. La cancelación terminará cuando haya conexión.'**
  String get recoveryCancellingBody;

  /// Rate limit explanation, followed by the time to try again.
  ///
  /// In es, this message translates to:
  /// **'El servidor ha puesto un límite para proteger tu lista. Se conserva lo que has hecho.'**
  String get recoveryTooManyKept;

  /// When the server limit lifts, today. hour is the hour of the time, for the article.
  ///
  /// In es, this message translates to:
  /// **'{hour, plural, =1{Se podrá volver a intentar a la {time}.} other{Se podrá volver a intentar a las {time}.}}'**
  String recoveryRetryAt(int hour, String time);

  /// When the server limit lifts, on another day.
  ///
  /// In es, this message translates to:
  /// **'{hour, plural, =1{Se podrá volver a intentar el {day} a la {time}.} other{Se podrá volver a intentar el {day} a las {time}.}}'**
  String recoveryRetryAtDay(int hour, String day, String time);

  /// The old code died with the departure of the last phone.
  ///
  /// In es, this message translates to:
  /// **'Tu código de recuperación anterior dejó de valer cuando salió del grupo el último móvil. Esas 24 palabras ya no recuperan la lista.'**
  String get recoveryDepartureNotice;

  /// Settings row value when the old code stopped working.
  ///
  /// In es, this message translates to:
  /// **'Ya no vale'**
  String get recoveryValueDeparted;

  /// On an empty phone whose code no longer exists: leaves recovery.
  ///
  /// In es, this message translates to:
  /// **'Volver al inicio'**
  String get recoverBackToStart;

  /// Progress while the phone leaves the family before erasing everything.
  ///
  /// In es, this message translates to:
  /// **'Saliendo del grupo antes de borrar. Puede tardar unos segundos.'**
  String get eraseAllLeaving;

  /// Title after erasing when the server did not confirm the departure.
  ///
  /// In es, this message translates to:
  /// **'Se han borrado los datos de Gift Huddle de este móvil'**
  String get eraseAllStillListedTitle;

  /// Body after erasing when the server did not confirm the departure.
  ///
  /// In es, this message translates to:
  /// **'Este móvil podría seguir apareciendo en «Móviles del grupo», y su código de recuperación, si creaste uno, podría seguir funcionando. Puedes quitarlo desde otro móvil del grupo.'**
  String get eraseAllStillListedBody;

  /// Where the gifts would be, when the inherited list needs this phone to reconnect.
  ///
  /// In es, this message translates to:
  /// **'Vuelve a conectar este móvil'**
  String get giftsReconnectTitle;

  /// Body under giftsReconnectTitle.
  ///
  /// In es, this message translates to:
  /// **'La lista sigue guardada. Para verla, conéctalo en persona con otro móvil del grupo.'**
  String get giftsReconnectBody;

  /// Button that leads to reconnecting.
  ///
  /// In es, this message translates to:
  /// **'Conectar este móvil'**
  String get giftsReconnectAction;

  /// In place of a gift count in a row.
  ///
  /// In es, this message translates to:
  /// **'Falta reconectar'**
  String get giftsReconnectShort;

  /// Connecting the web refused until this phone reconnects.
  ///
  /// In es, this message translates to:
  /// **'Antes de conectar la web, vuelve a conectar este móvil con otro del grupo.'**
  String get connectWebReconnectFirst;

  /// The invitation is held back by the server; time is a countdown like 0:45.
  ///
  /// In es, this message translates to:
  /// **'Volveremos a intentarlo en {time}.'**
  String pairingV2GuestPaused(String time);

  /// Screen reader text for the pause, without the ticking countdown.
  ///
  /// In es, this message translates to:
  /// **'Volveremos a intentarlo automáticamente.'**
  String get pairingV2GuestPausedSemantics;

  /// Web: the encrypted local write failed; the form stays open.
  ///
  /// In es, this message translates to:
  /// **'No se ha guardado en este ordenador. Inténtalo de nuevo antes de cerrar la pestaña.'**
  String get webLocalSaveFailed;

  /// Web status: gift moves waiting for a phone.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{Hay un cambio pendiente en «Para quién». Abre Gift Huddle en tu móvil para sincronizarlo.} other{Hay {count} cambios pendientes en «Para quién». Abre Gift Huddle en tu móvil para sincronizarlos.}}'**
  String webGiftMoveWaiting(int count);

  /// Web status: gift moves held by a conflict.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{Hay un cambio pendiente en «Para quién» porque se han elegido personas distintas para el mismo regalo.} other{Hay {count} cambios pendientes en «Para quién» porque para un mismo regalo se han elegido personas distintas.}}'**
  String webGiftMoveConflict(int count);

  /// A phone that was this person's before cannot invite a new phone for them.
  ///
  /// In es, this message translates to:
  /// **'Este móvil ya se usó como {name}. Para invitar a {name}, usa otro móvil del grupo.'**
  String pairingV2FormerSelf(String name);

  /// Aviso tras «Borrar todo»: el navegador conectado desde este móvil quizá conserve el acceso. Nombra la pantalla Móviles de la familia y la fila Olvidar este ordenador de la web.
  ///
  /// In es, this message translates to:
  /// **'La web que conectaste con este móvil podría seguir viendo la lista, y el código de recuperación, si creaste uno, podría seguir funcionando.\n\nEn otro móvil del grupo, quita este móvil en «Móviles del grupo». Después, en ese navegador, abre Ajustes y elige «Olvidar este ordenador».'**
  String get eraseAllWebStillOpenBody;

  /// Título: el cambio de código se canceló antes de confirmar las palabras nuevas.
  ///
  /// In es, this message translates to:
  /// **'No se ha cambiado el código'**
  String get recoveryProblemRotationCancelledTitle;

  /// Explicación del cambio de código cancelado.
  ///
  /// In es, this message translates to:
  /// **'Las palabras nuevas que viste ya no valen, ni el fichero que hayas guardado con ellas. Las anteriores siguen abriendo la lista. Puedes repetir el cambio cuando quieras.'**
  String get recoveryProblemRotationCancelledBody;

  /// Card of pending deliveries: how many older celebrations are not listed.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, =1{y 1 más} other{y {count} más}}'**
  String deliveryCardMore(int count);

  /// Título de la tarjeta de Ocasiones con las celebraciones pasadas que aún tienen regalos sin entregar.
  ///
  /// In es, this message translates to:
  /// **'Entregas pendientes'**
  String get deliveryCardTitle;

  /// Botón y título de la hoja para marcar como entregados.
  ///
  /// In es, this message translates to:
  /// **'Revisar entregas'**
  String get deliveryReviewAction;

  /// Aviso de la hoja de entregas: regalos comprados que van marcados.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{{count} regalo figura como comprado. Desmárcalo si todavía está en camino.} other{{count} regalos figuran como comprados. Desmarca los que todavía estén en camino.}}'**
  String deliveryBoughtNote(int count);

  /// Casilla que marca todo lo comprado, llegado y envuelto.
  ///
  /// In es, this message translates to:
  /// **'Seleccionar todos'**
  String get deliverySelectAll;

  /// Marcados de cuántos.
  ///
  /// In es, this message translates to:
  /// **'{selected} de {total}'**
  String deliveryCountOf(int selected, int total);

  /// Marcados de una celebración.
  ///
  /// In es, this message translates to:
  /// **'{total, plural, one{{selected} de {total} marcado} other{{selected} de {total} marcados}}'**
  String deliveryTickedOf(int selected, int total);

  /// Grupo aparte de la hoja de entregas.
  ///
  /// In es, this message translates to:
  /// **'Sin comprar e ideas'**
  String get deliveryNotBought;

  /// Junto al grupo de sin comprar e ideas.
  ///
  /// In es, this message translates to:
  /// **'aparte, sin marcar'**
  String get deliveryNotBoughtHint;

  /// Regalo comprado que se ha desmarcado.
  ///
  /// In es, this message translates to:
  /// **'Se queda pendiente'**
  String get deliveryStaysPending;

  /// Regalo que otra persona reservó: se ve sin casilla.
  ///
  /// In es, this message translates to:
  /// **'Lo ha reservado otra persona'**
  String get deliveryClaimed;

  /// Botón de abajo de la hoja de entregas.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, =0{Marcar como entregados} one{Marcar {count} como entregado} other{Marcar {count} como entregados}}'**
  String deliveryMarkAction(int count);

  /// Aviso tras marcar, con «Deshacer».
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{{count} regalo entregado} other{{count} regalos entregados}}'**
  String deliveryDone(int count);

  /// Aviso cuando al deshacer algunos ya habían cambiado.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{Se ha deshecho {count}.} other{Se han deshecho {count}.}} Los demás tienen cambios más recientes.'**
  String deliveryUndonePartly(int count);

  /// Aviso cuando al deshacer todos habían cambiado.
  ///
  /// In es, this message translates to:
  /// **'No se ha deshecho nada: hay cambios más recientes.'**
  String get deliveryUndoneNone;

  /// La hoja de entregas cuando ya no hay nada.
  ///
  /// In es, this message translates to:
  /// **'No queda nada por entregar'**
  String get deliveryNothingLeft;

  /// Fallo al marcar entregas, mover ideas o poner un presupuesto.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido guardar. Inténtalo de nuevo.'**
  String get deliveryFailed;

  /// Fila plegada con lo ya entregado.
  ///
  /// In es, this message translates to:
  /// **'Entregados ({count})'**
  String deliveredFold(int count);

  /// Sección de una celebración pasada: lo comprado que no ha llegado.
  ///
  /// In es, this message translates to:
  /// **'Por llegar'**
  String get sectionToArrive;

  /// Sección de una celebración pasada: lo llegado o envuelto sin entregar.
  ///
  /// In es, this message translates to:
  /// **'Por entregar'**
  String get sectionToGive;

  /// Fila plegada de una celebración pasada.
  ///
  /// In es, this message translates to:
  /// **'Sin comprar e ideas ({count})'**
  String sectionNotBought(int count);

  /// Resumen por persona de una celebración pasada.
  ///
  /// In es, this message translates to:
  /// **'Han recibido'**
  String get sectionReceived;

  /// Regalos de una celebración anterior sin entregar.
  ///
  /// In es, this message translates to:
  /// **'Pendientes de {year}'**
  String pendingBeforeYear(int year);

  /// Regalos de varias celebraciones anteriores sin entregar.
  ///
  /// In es, this message translates to:
  /// **'Pendientes de antes'**
  String get pendingBefore;

  /// Ideas de una celebración anterior.
  ///
  /// In es, this message translates to:
  /// **'Ideas de años anteriores'**
  String get oldIdeasTitle;

  /// Lleva todas las ideas a la siguiente celebración.
  ///
  /// In es, this message translates to:
  /// **'Pasar todas a {year}'**
  String oldIdeasMoveAll(int year);

  /// Lleva todas las ideas a la siguiente celebración (varios años).
  ///
  /// In es, this message translates to:
  /// **'Pasar todas'**
  String get oldIdeasMoveAllNext;

  /// Lleva una idea a la siguiente celebración.
  ///
  /// In es, this message translates to:
  /// **'Pasar a {occasion}'**
  String oldIdeaMove(String occasion);

  /// Lleva una idea a la siguiente celebración.
  ///
  /// In es, this message translates to:
  /// **'Pasar'**
  String get oldIdeaMoveNext;

  /// Lector de pantalla: botón de una idea antigua.
  ///
  /// In es, this message translates to:
  /// **'Pasar «{title}» a la próxima celebración'**
  String oldIdeaMoveLabel(String title);

  /// Aviso tras pasar ideas.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{{count} idea movida} other{{count} ideas movidas}}'**
  String ideasMoved(int count);

  /// Selector de la ficha: la lista de ahora.
  ///
  /// In es, this message translates to:
  /// **'Regalos'**
  String get personTabGifts;

  /// Selector de la ficha: lo recibido por año.
  ///
  /// In es, this message translates to:
  /// **'Historial'**
  String get personTabHistory;

  /// Cuántos regalos recibió ese año.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{Recibió {count} regalo} other{Recibió {count} regalos}}'**
  String historyReceived(int count);

  /// Una ocasión con el año de la celebración: «Navidad 2027».
  ///
  /// In es, this message translates to:
  /// **'{name} {year}'**
  String occasionOfYear(String name, int year);

  /// Selector de año de una ocasión (lector de pantalla).
  ///
  /// In es, this message translates to:
  /// **'Año'**
  String get occasionYearLabel;

  /// Botón de menú de la cabecera de una ocasión.
  ///
  /// In es, this message translates to:
  /// **'Más opciones'**
  String get occasionMore;

  /// En el historial, lo que queda sin entregar de antes.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{{count} regalo sigue pendiente} other{{count} regalos siguen pendientes}}'**
  String historyStillPending(int count);

  /// Título del selector de grupo.
  ///
  /// In es, this message translates to:
  /// **'Tus grupos'**
  String get groupsSheetTitle;

  /// Frase bajo el título del selector.
  ///
  /// In es, this message translates to:
  /// **'Solo se actualiza el abierto. Los nombres solo se ven en este móvil.'**
  String get groupsSheetHint;

  /// Lector de pantalla: el nombre tocable sobre el título.
  ///
  /// In es, this message translates to:
  /// **'Grupo abierto: {name}. Cambiar de grupo'**
  String groupsButtonLabel(String name);

  /// Lector de pantalla: el nombre tocable cuando hay cambios sin enviar.
  ///
  /// In es, this message translates to:
  /// **'Grupo abierto: {name}, con cambios sin enviar. Cambiar de grupo'**
  String groupsButtonPendingLabel(String name);

  /// Lector de pantalla: la etiqueta fija con el nombre del grupo.
  ///
  /// In es, this message translates to:
  /// **'Grupo: {name}'**
  String groupsNameLabelSemantics(String name);

  /// Estado del grupo abierto.
  ///
  /// In es, this message translates to:
  /// **'Al día'**
  String get groupsStatusUpToDate;

  /// Estado de un grupo con envío pendiente.
  ///
  /// In es, this message translates to:
  /// **'Cambios sin enviar'**
  String get groupsStatusPending;

  /// Estado de un grupo que no se ha conectado.
  ///
  /// In es, this message translates to:
  /// **'Solo en este móvil'**
  String get groupsStatusLocal;

  /// Estado de un grupo que dejó de sincronizar.
  ///
  /// In es, this message translates to:
  /// **'Sin sincronizar'**
  String get groupsStatusStopped;

  /// Estado de un grupo que no se puede abrir.
  ///
  /// In es, this message translates to:
  /// **'No se puede abrir'**
  String get groupsStatusBroken;

  /// Estado de un grupo que se empezó a quitar.
  ///
  /// In es, this message translates to:
  /// **'Falta terminar de quitarlo'**
  String get groupsStatusRemoving;

  /// Estado de una copia cuya identidad pasó a otro móvil.
  ///
  /// In es, this message translates to:
  /// **'Pasado a otro móvil. Solo lectura'**
  String get groupsStatusTransferred;

  /// Estado del código de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Código preparado'**
  String get groupsCodeReady;

  /// El grupo no tiene código de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Sin código de recuperación'**
  String get groupsCodeMissing;

  /// Código pendiente de confirmar o actualizar.
  ///
  /// In es, this message translates to:
  /// **'Código sin comprobar'**
  String get groupsCodeUnchecked;

  /// El código requiere atención.
  ///
  /// In es, this message translates to:
  /// **'Revisa el código de recuperación'**
  String get groupsCodeAttention;

  /// Fila del grupo abierto en «Grupos en este móvil».
  ///
  /// In es, this message translates to:
  /// **'Abierto · {status}'**
  String groupsOpenStatus(String status);

  /// Ajustes: línea bajo el nombre del grupo abierto.
  ///
  /// In es, this message translates to:
  /// **'Grupo abierto · {status}'**
  String groupsSettingsOpenGroup(String status);

  /// Ajustes: acción de la fila del grupo abierto.
  ///
  /// In es, this message translates to:
  /// **'Cambiar'**
  String get groupsSettingsSwitch;

  /// Ajustes: frase de la fila «Añadir otro grupo».
  ///
  /// In es, this message translates to:
  /// **'Aparte de este: otras personas y regalos.'**
  String get groupsSettingsAddHint;

  /// Acción del selector.
  ///
  /// In es, this message translates to:
  /// **'Crear un grupo'**
  String get groupsCreate;

  /// Acción del selector y de «Añadir otro grupo».
  ///
  /// In es, this message translates to:
  /// **'Unirme a un grupo'**
  String get groupsJoin;

  /// Acción del selector.
  ///
  /// In es, this message translates to:
  /// **'Gestionar grupos'**
  String get groupsManage;

  /// Por qué no se puede crear ni unirse.
  ///
  /// In es, this message translates to:
  /// **'Máximo {max} grupos en este móvil. Quita uno para añadir otro.'**
  String groupsLimitHint(int max);

  /// Título de la hoja del límite.
  ///
  /// In es, this message translates to:
  /// **'Ya tienes {max} grupos'**
  String groupsLimitTitle(int max);

  /// Título de la hoja y fila de Ajustes.
  ///
  /// In es, this message translates to:
  /// **'Añadir otro grupo'**
  String get groupsAddTitle;

  /// Frase de la hoja «Añadir otro grupo».
  ///
  /// In es, this message translates to:
  /// **'Va aparte del que tienes: no comparte personas, deseos ni compras.'**
  String get groupsAddHint;

  /// Puerta de «Añadir otro grupo».
  ///
  /// In es, this message translates to:
  /// **'Crear un grupo vacío'**
  String get groupsCreateEmpty;

  /// Frase de la puerta de crear.
  ///
  /// In es, this message translates to:
  /// **'Para empezar de cero, por ejemplo para los primos.'**
  String get groupsCreateEmptyHint;

  /// Frase de la puerta de unirse.
  ///
  /// In es, this message translates to:
  /// **'Con el QR o el enlace de quien ya está dentro.'**
  String get groupsJoinHint;

  /// Título al crear el segundo grupo: se nombran los dos.
  ///
  /// In es, this message translates to:
  /// **'Ponles nombre'**
  String get groupsNameBothTitle;

  /// Frase al nombrar los dos grupos.
  ///
  /// In es, this message translates to:
  /// **'Solo se ven en este móvil. Puedes cambiarlos cuando quieras.'**
  String get groupsNameBothHint;

  /// Título al crear un grupo cuando ya hay varios.
  ///
  /// In es, this message translates to:
  /// **'Ponle nombre'**
  String get groupsNameOneTitle;

  /// Frase al nombrar un grupo.
  ///
  /// In es, this message translates to:
  /// **'Solo se ve en este móvil. Puedes cambiarlo cuando quieras.'**
  String get groupsNameOneHint;

  /// Título al nombrar el grupo al que se acaba de unir.
  ///
  /// In es, this message translates to:
  /// **'Ya estás dentro'**
  String get groupsJoinedTitle;

  /// Frase al nombrar el grupo al que se acaba de unir.
  ///
  /// In es, this message translates to:
  /// **'¿Cómo quieres llamar a este grupo? Solo se ve en este móvil.'**
  String get groupsJoinedHint;

  /// Etiqueta del nombre del grupo que ya había.
  ///
  /// In es, this message translates to:
  /// **'El que ya tienes'**
  String get groupsCurrentNameField;

  /// Etiqueta del nombre del grupo nuevo.
  ///
  /// In es, this message translates to:
  /// **'El nuevo'**
  String get groupsNewNameField;

  /// Etiqueta del campo de nombre.
  ///
  /// In es, this message translates to:
  /// **'Nombre del grupo'**
  String get groupsNameField;

  /// Nombre propuesto para el grupo que ya había.
  ///
  /// In es, this message translates to:
  /// **'Casa'**
  String get groupsDefaultName;

  /// Nombre sugerido.
  ///
  /// In es, this message translates to:
  /// **'Los primos'**
  String get groupsSuggestionCousins;

  /// Nombre sugerido.
  ///
  /// In es, this message translates to:
  /// **'Amigos'**
  String get groupsSuggestionFriends;

  /// Nombre sugerido.
  ///
  /// In es, this message translates to:
  /// **'Trabajo'**
  String get groupsSuggestionWork;

  /// Error del campo de nombre.
  ///
  /// In es, this message translates to:
  /// **'Ya tienes un grupo con ese nombre.'**
  String get groupsNameTaken;

  /// Botón de crear con el nombre escrito.
  ///
  /// In es, this message translates to:
  /// **'Crear «{name}»'**
  String groupsCreateNamed(String name);

  /// Botón de crear sin nombre todavía.
  ///
  /// In es, this message translates to:
  /// **'Crear grupo'**
  String get groupsCreateButton;

  /// Botón al nombrar el grupo al que se acaba de unir.
  ///
  /// In es, this message translates to:
  /// **'Guardar y abrir'**
  String get groupsSaveAndOpen;

  /// Título de la hoja y fila para renombrar.
  ///
  /// In es, this message translates to:
  /// **'Cambiar nombre'**
  String get groupsRenameTitle;

  /// Frase de la hoja de renombrar.
  ///
  /// In es, this message translates to:
  /// **'Solo se ve en este móvil. No cambia nada a los demás.'**
  String get groupsRenameHint;

  /// Aviso tras crear o unirse.
  ///
  /// In es, this message translates to:
  /// **'Grupo «{name}» añadido.'**
  String groupsAddedNotice(String name);

  /// Aviso al salir de un grupo con cambios sin enviar.
  ///
  /// In es, this message translates to:
  /// **'Los cambios de «{name}» se enviarán cuando vuelvas a ese grupo.'**
  String groupsPendingNotice(String name);

  /// Aviso tras quitar un grupo.
  ///
  /// In es, this message translates to:
  /// **'«{name}» se ha quitado de este móvil.'**
  String groupsRemovedNotice(String name);

  /// Nota en Personas: principio en negrita.
  ///
  /// In es, this message translates to:
  /// **'Cambios sin enviar.'**
  String get groupsPendingNoteTitle;

  /// Nota en Personas: continuación.
  ///
  /// In es, this message translates to:
  /// **'Se enviarán al volver la conexión.'**
  String get groupsPendingNoteBody;

  /// Título de la pantalla y fila de Ajustes.
  ///
  /// In es, this message translates to:
  /// **'Grupos en este móvil'**
  String get groupsManageTitle;

  /// Subtítulo de la pantalla de gestión.
  ///
  /// In es, this message translates to:
  /// **'Los nombres solo se ven en este móvil.'**
  String get groupsManageHint;

  /// Fila de la ficha de un grupo cerrado.
  ///
  /// In es, this message translates to:
  /// **'Abrir este grupo'**
  String get groupsOpenThis;

  /// Sección de la ficha de un grupo.
  ///
  /// In es, this message translates to:
  /// **'En este móvil'**
  String get groupsThisPhoneSection;

  /// Fila de la ficha de un grupo.
  ///
  /// In es, this message translates to:
  /// **'Dejar de sincronizar'**
  String get groupsStopSync;

  /// Frase de «Dejar de sincronizar».
  ///
  /// In es, this message translates to:
  /// **'Te quedas con una copia aquí. No envía ni recibe cambios.'**
  String get groupsStopSyncHint;

  /// Fila destructiva de la ficha de un grupo.
  ///
  /// In es, this message translates to:
  /// **'Quitar este grupo del móvil'**
  String get groupsRemoveRow;

  /// Frase de «Quitar este grupo»; count es cuántos grupos quedan.
  ///
  /// In es, this message translates to:
  /// **'Se borran sus datos de este móvil. {count, plural, one{El otro grupo sigue igual.} other{Los demás grupos siguen igual.}}'**
  String groupsRemoveRowHint(int count);

  /// Título del diálogo de quitar.
  ///
  /// In es, this message translates to:
  /// **'¿Quitar «{name}» de este móvil?'**
  String groupsRemoveTitle(String name);

  /// Qué se borra, cuando queda un solo grupo más.
  ///
  /// In es, this message translates to:
  /// **'Se borran de este móvil sus personas y regalos. «{other}» y el PIN no cambian.'**
  String groupsRemoveDataOneOther(String other);

  /// Qué se borra, cuando quedan varios grupos.
  ///
  /// In es, this message translates to:
  /// **'Se borran de este móvil sus personas y regalos. Los demás grupos y el PIN no cambian.'**
  String get groupsRemoveData;

  /// Qué pasa con el acceso cuando hay (o puede haber) otros móviles.
  ///
  /// In es, this message translates to:
  /// **'Este móvil y sus navegadores dejan de tener acceso. Los demás móviles conservan su copia.'**
  String get groupsRemoveAccess;

  /// El grupo no está en ningún otro móvil.
  ///
  /// In es, this message translates to:
  /// **'Este grupo solo está en este móvil: no hay otra copia y no se puede deshacer.'**
  String get groupsRemoveOnlyHere;

  /// El grupo tiene código y se va a invalidar.
  ///
  /// In es, this message translates to:
  /// **'Su código de recuperación dejará de servir.'**
  String get groupsRemoveCodeStops;

  /// Aviso del diálogo de quitar.
  ///
  /// In es, this message translates to:
  /// **'Hay cambios sin enviar. Se intentarán enviar antes de salir.'**
  String get groupsRemovePending;

  /// Sin código y con otros móviles.
  ///
  /// In es, this message translates to:
  /// **'Este móvil no tiene un código de recuperación para este grupo. Para volver a entrar, necesitarás una invitación de otro móvil que siga conectado.'**
  String get groupsRemoveNoCodeOthers;

  /// Aviso al quitar un grupo que no está en ningún otro móvil pero sí en algún navegador.
  ///
  /// In es, this message translates to:
  /// **'Este es el último móvil del grupo. También se desconectarán los navegadores que vinculaste con él. Si lo quitas, perderás la lista y no podrás recuperarla.'**
  String get groupsRemoveLastPhone;

  /// Aviso al quitar un grupo con código cuando no se sabe si hay más móviles.
  ///
  /// In es, this message translates to:
  /// **'Si no está en ningún otro móvil, sus personas y regalos se pierden para siempre.'**
  String get groupsRemoveMaybeLast;

  /// Sin código y sin saber si hay otros móviles.
  ///
  /// In es, this message translates to:
  /// **'Este grupo no tiene código de recuperación. Si no está en ningún otro móvil, sus personas y regalos se pierden para siempre.'**
  String get groupsRemoveNoCodeUnknown;

  /// Sin código y solo en este móvil.
  ///
  /// In es, this message translates to:
  /// **'No hay código de recuperación ni otra copia: sus personas y regalos se pierden para siempre.'**
  String get groupsRemoveNoCodeOnly;

  /// No description provided for @groupsRemoveBroken.
  ///
  /// In es, this message translates to:
  /// **'Como no se puede abrir, se quita solo de este móvil.'**
  String get groupsRemoveBroken;

  /// Quitar una copia transferida.
  ///
  /// In es, this message translates to:
  /// **'Este grupo pasó a otro móvil. Aquí solo se borra la copia de lectura.'**
  String get groupsRemoveTransferred;

  /// Botón destructivo del diálogo.
  ///
  /// In es, this message translates to:
  /// **'Quitar «{name}»'**
  String groupsRemoveConfirm(String name);

  /// Quitar sin red.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido contactar con el servidor'**
  String get groupsOfflineTitle;

  /// Cuerpo al quitar sin red.
  ///
  /// In es, this message translates to:
  /// **'«{name}» sigue en este móvil. Puedes reintentarlo más tarde o quitarlo solo aquí.'**
  String groupsOfflineBody(String name);

  /// Botón: dejarlo para luego.
  ///
  /// In es, this message translates to:
  /// **'Reintentar más tarde'**
  String get groupsOfflineLater;

  /// Botón: borrar solo aquí.
  ///
  /// In es, this message translates to:
  /// **'Quitar solo en este móvil'**
  String get groupsOfflineLocal;

  /// Segunda confirmación.
  ///
  /// In es, this message translates to:
  /// **'¿Quitar solo en este móvil?'**
  String get groupsLocalOnlyTitle;

  /// Segunda confirmación: lo que se pierde.
  ///
  /// In es, this message translates to:
  /// **'Los cambios sin enviar de «{name}» se pierden.'**
  String groupsLocalOnlyPending(String name);

  /// Segunda confirmación, con código de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Este móvil, sus navegadores y el código de recuperación pueden seguir dando acceso hasta que alguien los quite desde otro móvil.'**
  String get groupsLocalOnlyAccess;

  /// Segunda confirmación, sin código de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Este móvil y sus navegadores pueden seguir dando acceso hasta que alguien los quite desde otro móvil.'**
  String get groupsLocalOnlyAccessNoCode;

  /// Botón destructivo de la segunda confirmación.
  ///
  /// In es, this message translates to:
  /// **'Quitar solo aquí'**
  String get groupsLocalOnlyConfirm;

  /// Hoja de destino de una copia importada.
  ///
  /// In es, this message translates to:
  /// **'Añadir la copia'**
  String get groupsImportTitle;

  /// Frase de la hoja de destino.
  ///
  /// In es, this message translates to:
  /// **'Comprueba a qué grupo va. La copia puede cambiar y borrar cosas de su lista.'**
  String get groupsImportHint;

  /// Grupo que no admite la copia.
  ///
  /// In es, this message translates to:
  /// **'Esta copia no es de este grupo'**
  String get groupsImportWrongGroup;

  /// El destino no es el grupo abierto.
  ///
  /// In es, this message translates to:
  /// **'Ojo: «{name}» no es el grupo que tienes abierto.'**
  String groupsImportNotOpen(String name);

  /// Botón que confirma el destino.
  ///
  /// In es, this message translates to:
  /// **'Añadir a «{name}»'**
  String groupsImportConfirm(String name);

  /// Botón desactivado sin destino.
  ///
  /// In es, this message translates to:
  /// **'Elige un grupo'**
  String get groupsImportChoose;

  /// Copia sin destino.
  ///
  /// In es, this message translates to:
  /// **'Esta copia no es de ningún grupo de este móvil'**
  String get groupsImportNoneTitle;

  /// Copia sin destino: cuerpo.
  ///
  /// In es, this message translates to:
  /// **'No se ha añadido nada.'**
  String get groupsImportNoneBody;

  /// Pantalla mientras se cambia de grupo.
  ///
  /// In es, this message translates to:
  /// **'Abriendo «{name}»'**
  String groupsSwitchingTitle(String name);

  /// Cambiando: se guarda el grupo que se deja.
  ///
  /// In es, this message translates to:
  /// **'Guardando los cambios de «{name}»'**
  String groupsSwitchingSaving(String name);

  /// Cambiando: se intenta enviar lo pendiente.
  ///
  /// In es, this message translates to:
  /// **'Enviando los cambios de «{name}»'**
  String groupsSwitchingSending(String name);

  /// Cambiando: se abre el grupo elegido.
  ///
  /// In es, this message translates to:
  /// **'Un momento'**
  String get groupsSwitchingWait;

  /// Un grupo que todavía no tiene nombre privado.
  ///
  /// In es, this message translates to:
  /// **'Grupo sin nombre'**
  String get groupsUnnamed;

  /// Aviso: el grupo elegido no se abre y se queda el de antes.
  ///
  /// In es, this message translates to:
  /// **'«{name}» no se ha podido abrir. No se ha borrado nada.'**
  String groupsBrokenNotice(String name);

  /// Aviso: un cambio en los grupos no ha salido.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido hacer. No ha cambiado nada.'**
  String get groupsActionFailed;

  /// Título: algo impide añadir un grupo.
  ///
  /// In es, this message translates to:
  /// **'Ahora no se puede añadir otro grupo'**
  String get groupsAddBlockedTitle;

  /// No se puede añadir: la identidad del grupo está cambiando.
  ///
  /// In es, this message translates to:
  /// **'Tu grupo tiene un cambio a medias, como una recuperación o un cambio de código. Con conexión suele acabar solo. Si sigue igual, revisa tu código de recuperación.'**
  String get groupsAddBlockedOperation;

  /// Botón: abre Código de recuperación.
  ///
  /// In es, this message translates to:
  /// **'Revisar el código'**
  String get groupsAddBlockedOperationAction;

  /// No se puede añadir: hay un documento sin dueño. No se arregla solo.
  ///
  /// In es, this message translates to:
  /// **'En este móvil hay datos que la app no reconoce. No los borra por si son tuyos, y mientras sigan ahí no se puede añadir otro grupo. El que tienes funciona igual.'**
  String get groupsAddBlockedOther;

  /// No se puede añadir: las partes del grupo no concuerdan.
  ///
  /// In es, this message translates to:
  /// **'Algo de lo guardado de tu grupo no encaja y por eso no se puede añadir otro. No se ha borrado nada y puedes seguir usándolo igual.'**
  String get groupsAddBlockedDamaged;

  /// No se puede añadir: el almacenamiento no responde.
  ///
  /// In es, this message translates to:
  /// **'El móvil no ha podido leer lo guardado. No ha cambiado nada: vuelve a intentarlo en un momento.'**
  String get groupsAddBlockedStorage;

  /// Pantalla del PIN antes de quitar un grupo.
  ///
  /// In es, this message translates to:
  /// **'Escribe tu PIN para quitar «{name}» de este móvil.'**
  String groupsRemovePin(String name);

  /// Huella o rostro antes de quitar un grupo.
  ///
  /// In es, this message translates to:
  /// **'Confirma que eres tú para quitar el grupo'**
  String get groupsRemoveBiometric;

  /// Mientras se quita un grupo.
  ///
  /// In es, this message translates to:
  /// **'Quitando «{name}»'**
  String groupsRemoving(String name);

  /// Aviso: quitar un grupo ha fallado antes de decidirse.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido quitar «{name}». Sigue en este móvil.'**
  String groupsRemoveFailed(String name);

  /// Reparación, con varios grupos.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido abrir «{name}»'**
  String repairGroupTitle(String name);

  /// Reparación: antes de los botones para abrir otro grupo.
  ///
  /// In es, this message translates to:
  /// **'Tus otros grupos siguen aquí.'**
  String get repairOtherGroups;

  /// Botón: abre otro grupo del móvil.
  ///
  /// In es, this message translates to:
  /// **'Abrir «{name}»'**
  String groupsOpenNamed(String name);

  /// «Borrar todo» con varios grupos.
  ///
  /// In es, this message translates to:
  /// **'Se borran de este móvil todos tus grupos ({names}), el PIN y los ajustes, y la app vuelve a empezar de cero. No se puede deshacer. Los demás móviles de cada grupo conservan su copia.'**
  String eraseAllConfirmGroups(String names);

  /// «Borrar todo» con varios grupos que sincronizan.
  ///
  /// In es, this message translates to:
  /// **'Antes, este móvil intentará desconectar los navegadores que conectaste con él y salir de cada grupo. Si en alguno no queda nadie más conectado, también se borra su copia cifrada. Si no se puede confirmar, los datos de este móvil se borran igualmente.'**
  String get eraseAllConfirmGroupsServer;

  /// Fila de la ficha de un grupo que no se abre.
  ///
  /// In es, this message translates to:
  /// **'Ver qué pasa'**
  String get groupsSeeProblem;

  /// Título de la pantalla de un grupo que no se abre.
  ///
  /// In es, this message translates to:
  /// **'«{name}» no se puede abrir'**
  String groupsBrokenTitle(String name);

  /// Explicación en la pantalla de un grupo que no se abre (falta una clave o está dañado).
  ///
  /// In es, this message translates to:
  /// **'En este móvil no se pueden leer sus datos. No se ha borrado nada y los demás grupos funcionan.'**
  String get groupsBrokenBody;

  /// Botón y título de la ayuda para recuperar un grupo que no se abre.
  ///
  /// In es, this message translates to:
  /// **'Recuperar con mi código'**
  String get groupsBrokenRecover;

  /// Botón: vuelve a leer lo guardado y prueba otra vez.
  ///
  /// In es, this message translates to:
  /// **'Volver a buscar los grupos'**
  String get groupsSearchAgain;

  /// Botón de la pantalla de un grupo que no se abre: abre el selector.
  ///
  /// In es, this message translates to:
  /// **'Abrir otro grupo'**
  String get groupsOpenAnother;

  /// Aviso: tras buscar otra vez, el grupo ya se abre.
  ///
  /// In es, this message translates to:
  /// **'Grupos revisados. No se ha borrado nada.'**
  String get groupsSearched;

  /// Aviso: tras buscar otra vez, el grupo sigue sin abrirse.
  ///
  /// In es, this message translates to:
  /// **'Sigue sin poder abrirse. No se ha borrado nada.'**
  String get groupsStillBroken;

  /// Aviso: iba a quitarse un grupo que no se abría y ahora sí se abre.
  ///
  /// In es, this message translates to:
  /// **'«{name}» ya se abre. No se ha borrado nada.'**
  String groupsOpensAgain(String name);

  /// Ayuda para recuperar con el código.
  ///
  /// In es, this message translates to:
  /// **'Solo se puede en un móvil sin ningún grupo.'**
  String get groupsRecoverOnlyEmpty;

  /// Ayuda para recuperar con el código.
  ///
  /// In es, this message translates to:
  /// **'Este móvil tiene otros grupos: aquí no se sustituye ni se borra nada.'**
  String get groupsRecoverNothingReplaced;

  /// Primer paso para recuperar en otro móvil.
  ///
  /// In es, this message translates to:
  /// **'Instala Gift Huddle en un móvil sin ningún grupo.'**
  String get groupsRecoverStep1;

  /// Segundo paso; button es el texto del botón de la bienvenida.
  ///
  /// In es, this message translates to:
  /// **'Elige «{button}».'**
  String groupsRecoverStep2(String button);

  /// Tercer paso para recuperar en otro móvil.
  ///
  /// In es, this message translates to:
  /// **'Usa las 24 palabras, el QR o el fichero de «{name}».'**
  String groupsRecoverStep3(String name);

  /// Bajo «Unirme a un grupo»: no se toca lo que hay.
  ///
  /// In es, this message translates to:
  /// **'Se añade aparte. Los que ya tienes no cambian.'**
  String get groupJoinSheetHint;

  /// Título al llegar una invitación con un grupo ya en el móvil.
  ///
  /// In es, this message translates to:
  /// **'Te invitan a otro grupo'**
  String get groupJoinInvitedTitle;

  /// Bajo «Te invitan a otro grupo».
  ///
  /// In es, this message translates to:
  /// **'Se añade aparte del tuyo. No cambia nada en el que ya tienes.'**
  String get groupJoinInvitedBody;

  /// La invitación es de un grupo que ya está en el móvil.
  ///
  /// In es, this message translates to:
  /// **'Ya tienes este grupo en este móvil.'**
  String get groupJoinKnown;

  /// La entrada sigue en marcha, pero el servidor no responde.
  ///
  /// In es, this message translates to:
  /// **'Sin conexión. Se sigue intentando.'**
  String get groupJoinRetrying;

  /// Se abrió otra invitación con una entrada a medias.
  ///
  /// In es, this message translates to:
  /// **'Tienes esta entrada a medias. Termínala o cancélala antes de abrir otra invitación.'**
  String get groupJoinOneAtATime;

  /// Al abrir la app con una entrada sin terminar.
  ///
  /// In es, this message translates to:
  /// **'Te falta comparar un código para entrar en un grupo.'**
  String get groupJoinHalfwayNotice;

  /// Botón: vuelve a la entrada que quedó a medias.
  ///
  /// In es, this message translates to:
  /// **'Seguir'**
  String get groupJoinContinue;

  /// El otro móvil dio acceso con la pantalla de unirse cerrada.
  ///
  /// In es, this message translates to:
  /// **'«{name}» ya está en este móvil.'**
  String groupJoinedNotice(String name);

  /// Una entrada a medias que ya no se puede terminar.
  ///
  /// In es, this message translates to:
  /// **'No has entrado en el grupo: la invitación ya no vale. Pide otra.'**
  String get groupJoinLostNotice;

  /// Nombre que lleva un grupo recién añadido hasta que se elige otro.
  ///
  /// In es, this message translates to:
  /// **'Grupo nuevo'**
  String get groupJoinDefaultName;

  /// Volver a conectar un grupo que ya está en este móvil.
  ///
  /// In es, this message translates to:
  /// **'Volver a conectar este grupo'**
  String get groupReconnectTitle;

  /// Bajo «Volver a conectar este grupo».
  ///
  /// In es, this message translates to:
  /// **'Con el QR o el enlace de otro móvil del grupo.'**
  String get groupReconnectHint;

  /// La invitación no es del grupo que se quiere volver a conectar.
  ///
  /// In es, this message translates to:
  /// **'Esta invitación es de otro grupo. Para añadirlo, elige «Unirme a otro grupo».'**
  String get groupReconnectOther;

  /// Placa sobre el nombre del grupo al invitar.
  ///
  /// In es, this message translates to:
  /// **'Vas a dar acceso a'**
  String get groupsAccessGiving;

  /// Placa al comparar el código en el móvil que invita.
  ///
  /// In es, this message translates to:
  /// **'Si coincide, entrará en'**
  String get groupsAccessMatch;

  /// Placa al conectar la web.
  ///
  /// In es, this message translates to:
  /// **'La web verá solo el grupo'**
  String get groupsAccessWeb;

  /// En la placa, un grupo sin personas.
  ///
  /// In es, this message translates to:
  /// **'Todavía nadie'**
  String get groupsAccessNobody;

  /// En la placa, cuántos móviles y navegadores tienen acceso.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{Ahora solo la ve este móvil} other{Ya tienen acceso {count} móviles}}'**
  String groupsAccessPhones(int count);

  /// En la placa, móviles y navegadores con acceso, cada cosa por su nombre.
  ///
  /// In es, this message translates to:
  /// **'{phones, plural, one{1 móvil} other{{phones} móviles}} y {browsers, plural, one{1 navegador} other{{browsers} navegadores}} con acceso'**
  String groupsAccessWithBrowsers(int phones, int browsers);

  /// En la placa, abre el selector de grupos.
  ///
  /// In es, this message translates to:
  /// **'No es este grupo'**
  String get groupsNotThisGroup;

  /// Junto al enlace de invitación.
  ///
  /// In es, this message translates to:
  /// **'El nombre «{name}» no viaja: solo lo ves tú.'**
  String groupsNameNotSent(String name);

  /// Botón que crea la invitación con enlace.
  ///
  /// In es, this message translates to:
  /// **'Crear enlace para «{name}»'**
  String groupsCreateLink(String name);

  /// Botón que da acceso tras comparar el código.
  ///
  /// In es, this message translates to:
  /// **'Coinciden: dar acceso a «{name}»'**
  String groupsMatchGive(String name);

  /// Botón que abre la cámara para conectar la web.
  ///
  /// In es, this message translates to:
  /// **'Escanear y conectar «{name}»'**
  String groupsScanConnect(String name);

  /// Sobre el QR de invitar.
  ///
  /// In es, this message translates to:
  /// **'Este código da acceso a «{name}».'**
  String groupsCodeGivesAccess(String name);

  /// Al conectar la web, con varios grupos.
  ///
  /// In es, this message translates to:
  /// **'Cada navegador ve un solo grupo. Si luego cambias de grupo en el móvil, la web no cambia.'**
  String get groupsWebOneGroup;

  /// Tras dar acceso, con varios grupos.
  ///
  /// In es, this message translates to:
  /// **'Acceso a «{name}» enviado. El otro móvil tiene que completar la conexión.'**
  String groupsAccessSent(String name);

  /// Bajo cada paso de unirse a otro grupo.
  ///
  /// In es, this message translates to:
  /// **'Se añade aparte. «{name}» no cambia.'**
  String groupJoinAddedBeside(String name);

  /// Cierra una invitación sin pedir nada.
  ///
  /// In es, this message translates to:
  /// **'Ahora no'**
  String get groupJoinNotNow;

  /// Junto a cada grupo que ya se tiene, al unirse a otro.
  ///
  /// In es, this message translates to:
  /// **'No cambia'**
  String get groupJoinNoChange;

  /// Junto al grupo nuevo de la invitación.
  ///
  /// In es, this message translates to:
  /// **'Se añade'**
  String get groupJoinAdded;

  /// Título mientras se lee la invitación.
  ///
  /// In es, this message translates to:
  /// **'Leyendo la invitación'**
  String get groupJoinReading;

  /// Título mientras el otro móvil no ha enviado el código.
  ///
  /// In es, this message translates to:
  /// **'Falta el otro móvil'**
  String get groupJoinWaitingTitle;

  /// Qué hay que hacer mientras no llega el código.
  ///
  /// In es, this message translates to:
  /// **'El otro móvil tiene que seguir en la pantalla de la invitación.'**
  String get groupJoinKeepOpen;

  /// Título tras confirmar el código en este móvil.
  ///
  /// In es, this message translates to:
  /// **'Falta que te den acceso'**
  String get groupJoinApprovalTitle;

  /// Título mientras se guarda el grupo.
  ///
  /// In es, this message translates to:
  /// **'Te han dado acceso'**
  String get groupJoinInstallingTitle;

  /// Mientras se guarda el grupo.
  ///
  /// In es, this message translates to:
  /// **'Guardando el grupo en este móvil. Un momento.'**
  String get groupJoinInstallingBody;

  /// La invitación es de un grupo de este móvil, que está fuera de él o, solo en su copia, se ha quedado en otra.
  ///
  /// In es, this message translates to:
  /// **'Para sincronizarlo con quien te invita, vuelve a conectarlo.'**
  String get groupJoinKnownOut;

  /// La invitación es de otra copia de un grupo de este móvil, y por lo que este sabe en la de aquí puede haber más móviles. También puede que le hayan quitado y aún no lo sepa: tiene que ser verdad en los dos casos, sin afirmar que ahora comparte con nadie. Se dice junto a «Volver a conectar» y en su confirmación.
  ///
  /// In es, this message translates to:
  /// **'Esta invitación es de otra copia de este grupo. Si te conectas a ella, este móvil dejará la que tiene ahora: quien siga en esa no verá lo que cambies aquí.'**
  String get groupJoinKnownOtherCopy;

  /// La invitación es de un grupo de este móvil al que ya no está conectado (le quitaron o dejó de sincronizar). Volver a conectarlo sustituye lo que tiene, no lo mezcla. Va encima de «Volver a conectar este grupo».
  ///
  /// In es, this message translates to:
  /// **'Ya tienes este grupo, pero este móvil ya no está conectado a él. Si lo vuelves a conectar con esta invitación, lo de aquí se sustituye por lo del otro móvil y los cambios sin enviar se pierden.'**
  String get groupJoinKnownDisconnected;

  /// Título de una entrada cancelada.
  ///
  /// In es, this message translates to:
  /// **'No has entrado'**
  String get groupJoinCancelledTitle;

  /// Título de una invitación caducada.
  ///
  /// In es, this message translates to:
  /// **'La invitación ya no vale'**
  String get groupJoinGoneTitle;

  /// Qué hacer si la invitación ya no vale.
  ///
  /// In es, this message translates to:
  /// **'Ha caducado o no se ha aceptado. Pide otra a quien te invitó.'**
  String get groupJoinGoneBody;

  /// Título si una de las dos versiones es antigua.
  ///
  /// In es, this message translates to:
  /// **'Hay que actualizar'**
  String get groupJoinUpdateTitle;

  /// Título si no se ha llegado al servidor.
  ///
  /// In es, this message translates to:
  /// **'Sin conexión'**
  String get groupJoinOfflineTitle;

  /// Título de un fallo sin causa conocida.
  ///
  /// In es, this message translates to:
  /// **'No se ha podido completar'**
  String get groupJoinFailedTitle;

  /// Aviso tras terminar mal una entrada ya aprobada.
  ///
  /// In es, this message translates to:
  /// **'Puede que el otro móvil muestre este como conectado. Si es así, quítalo allí en «{screen}».'**
  String groupJoinLeftover(String screen);

  /// Botón del aviso de grupo añadido.
  ///
  /// In es, this message translates to:
  /// **'Abrir'**
  String get groupJoinNoticeOpen;

  /// Sobre el nombre del grupo al volver a conectarlo.
  ///
  /// In es, this message translates to:
  /// **'Vas a volver a conectar'**
  String get groupReconnectPlate;

  /// Tras no haber entrado en otro grupo.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{El grupo que ya tienes no ha cambiado.} other{Los grupos que ya tienes no han cambiado.}}'**
  String groupJoinUntouched(int count);

  /// Título: llega una invitación o un aviso de otro grupo con un formulario a medias.
  ///
  /// In es, this message translates to:
  /// **'Tienes algo sin guardar'**
  String get inviteUnsavedTitle;

  /// Con un formulario a medias, al llegar una invitación.
  ///
  /// In es, this message translates to:
  /// **'Guárdalo o descártalo para abrir la invitación. Si sigues editando, se abrirá cuando termines.'**
  String get inviteUnsavedBody;

  /// Con un formulario a medias, al tocar un aviso que lleva a otro grupo.
  ///
  /// In es, this message translates to:
  /// **'Guárdalo o descártalo antes de ir a otro grupo.'**
  String get groupUnsavedBody;

  /// Al final de una ocasión con presupuesto, tras «Disponible» o «Te pasas»: el límite se puso para la celebración anterior.
  ///
  /// In es, this message translates to:
  /// **'El límite es el de la celebración anterior'**
  String get budgetFromLastYear;

  /// Como budgetFromLastYear, cuando se puso hace más de un año.
  ///
  /// In es, this message translates to:
  /// **'El límite es el de {year}'**
  String budgetFromYear(String year);

  /// Delante del chip con la ocasión o con quién regala que se propone en el primer regalo de una persona.
  ///
  /// In es, this message translates to:
  /// **'Sugerencia'**
  String get editorSuggested;

  /// Bajo el precio de un regalo sin nadie asignado en «Quién regala».
  ///
  /// In es, this message translates to:
  /// **'Este importe todavía no cuenta en el gasto de casa.'**
  String get giftAmountNotCounted;

  /// Personas y Reparto: solo hay ideas, nada que comprar todavía.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{{count} idea} other{{count} ideas}}'**
  String purchaseOnlyIdeas(int count);

  /// Reparto: bajo la cifra de una celda que solo tiene ideas, qué son esas cosas. Una palabra.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{idea} other{ideas}}'**
  String repartoCellIdeas(int count);

  /// Personas y Reparto: lo que falta por comprar y, aparte, las ideas.
  ///
  /// In es, this message translates to:
  /// **'{ideas, plural, one{{toBuy} por comprar · {ideas} idea} other{{toBuy} por comprar · {ideas} ideas}}'**
  String purchaseToBuyIdeas(int toBuy, int ideas);

  /// Como personCompletionDone, cuando además quedan ideas para esa ocasión.
  ///
  /// In es, this message translates to:
  /// **'{count, plural, one{Todo comprado para {occasion} · {count} idea} other{Todo comprado para {occasion} · {count} ideas}}'**
  String personCompletionDoneIdeas(String occasion, int count);

  /// Bajo «Tu nombre» al crear un grupo.
  ///
  /// In es, this message translates to:
  /// **'Los regalos para ti quedan ocultos en este móvil. Para cambiar quién eres, tendrás que salir del grupo y volver a unirte.'**
  String get groupsSelfNameHint;

  /// Nombre del diseño «Víspera»; es un nombre propio.
  ///
  /// In es, this message translates to:
  /// **'Víspera'**
  String get accentVispera;

  /// Cabecera de la sección donde se elige el diseño de la app.
  ///
  /// In es, this message translates to:
  /// **'Diseño'**
  String get appearanceDesignSection;

  /// Etiqueta accesible del grupo de las dos casillas de diseño.
  ///
  /// In es, this message translates to:
  /// **'Diseño de la app'**
  String get appearanceDesignGroup;

  /// Nombre del diseño de siempre.
  ///
  /// In es, this message translates to:
  /// **'Clásico'**
  String get designClassic;

  /// Nombre del color verde oscuro.
  ///
  /// In es, this message translates to:
  /// **'Bosque'**
  String get accentForest;

  /// Nombre de la casilla y título de la hoja del color que elige la persona.
  ///
  /// In es, this message translates to:
  /// **'Color propio'**
  String get accentCustom;

  /// Nombre corto del color propio, junto a su código.
  ///
  /// In es, this message translates to:
  /// **'Propio'**
  String get accentCustomShort;

  /// Lo que hace tocar la casilla del color propio (lector de pantalla: «toca dos veces para…»).
  ///
  /// In es, this message translates to:
  /// **'abrir el selector de color'**
  String get accentCustomOpenHint;

  /// Color propio elegido, con su código.
  ///
  /// In es, this message translates to:
  /// **'Propio · {hex}'**
  String accentCustomValue(String hex);

  /// Control del área de color (lector de pantalla).
  ///
  /// In es, this message translates to:
  /// **'Saturación'**
  String get colorEditorSaturation;

  /// Control del área de color (lector de pantalla).
  ///
  /// In es, this message translates to:
  /// **'Brillo'**
  String get colorEditorBrightness;

  /// Barra de matiz (lector de pantalla).
  ///
  /// In es, this message translates to:
  /// **'Matiz'**
  String get colorEditorHue;

  /// Campo R (lector de pantalla).
  ///
  /// In es, this message translates to:
  /// **'Rojo'**
  String get colorEditorRed;

  /// Campo G (lector de pantalla).
  ///
  /// In es, this message translates to:
  /// **'Verde'**
  String get colorEditorGreen;

  /// Campo B (lector de pantalla).
  ///
  /// In es, this message translates to:
  /// **'Azul'**
  String get colorEditorBlue;

  /// Lo escrito en Hex no es un color.
  ///
  /// In es, this message translates to:
  /// **'Escribe 3 o 6 cifras hexadecimales, como #0F6E8C.'**
  String get colorEditorHexError;

  /// Lo escrito en R, G o B no vale.
  ///
  /// In es, this message translates to:
  /// **'R, G y B van de 0 a 255.'**
  String get colorEditorRgbError;

  /// El color pedido se lee bien. {ratio} es un número con un decimal.
  ///
  /// In es, this message translates to:
  /// **'Se usa tal cual. Contraste {ratio}:1.'**
  String colorEditorAsIs(String ratio);

  /// La app corrige el color aclarándolo.
  ///
  /// In es, this message translates to:
  /// **'Para que se lea, la app usa {hex}, más claro. Contraste {ratio}:1.'**
  String colorEditorLighter(String hex, String ratio);

  /// La app corrige el color oscureciéndolo.
  ///
  /// In es, this message translates to:
  /// **'Para que se lea, la app usa {hex}, más oscuro. Contraste {ratio}:1.'**
  String colorEditorDarker(String hex, String ratio);

  /// Botón que guarda el color propio y lo pone.
  ///
  /// In es, this message translates to:
  /// **'Usar este color'**
  String get colorEditorUse;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['ca', 'en', 'es'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'ca':
      return AppLocalizationsCa();
    case 'en':
      return AppLocalizationsEn();
    case 'es':
      return AppLocalizationsEs();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
