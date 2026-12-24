// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'types.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// dart format off
T _$identity<T>(T value) => value;

/// @nodoc
mixin _$AuthPromptState {
  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType && other is AuthPromptState);
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  String toString() {
    return 'AuthPromptState()';
  }
}

/// @nodoc
class $AuthPromptStateCopyWith<$Res> {
  $AuthPromptStateCopyWith(
      AuthPromptState _, $Res Function(AuthPromptState) __);
}

/// Adds pattern-matching-related methods to [AuthPromptState].
extension AuthPromptStatePatterns on AuthPromptState {
  /// A variant of `map` that fallback to returning `orElse`.
  ///
  /// It is equivalent to doing:
  /// ```dart
  /// switch (sealedClass) {
  ///   case final Subclass value:
  ///     return ...;
  ///   case _:
  ///     return orElse();
  /// }
  /// ```

  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(AuthPromptState_NeedApiCredentials value)?
        needApiCredentials,
    TResult Function(AuthPromptState_CodeSent value)? codeSent,
    TResult Function(AuthPromptState_NeedPassword value)? needPassword,
    TResult Function(AuthPromptState_Authenticated value)? authenticated,
    required TResult orElse(),
  }) {
    final _that = this;
    switch (_that) {
      case AuthPromptState_NeedApiCredentials() when needApiCredentials != null:
        return needApiCredentials(_that);
      case AuthPromptState_CodeSent() when codeSent != null:
        return codeSent(_that);
      case AuthPromptState_NeedPassword() when needPassword != null:
        return needPassword(_that);
      case AuthPromptState_Authenticated() when authenticated != null:
        return authenticated(_that);
      case _:
        return orElse();
    }
  }

  /// A `switch`-like method, using callbacks.
  ///
  /// Callbacks receives the raw object, upcasted.
  /// It is equivalent to doing:
  /// ```dart
  /// switch (sealedClass) {
  ///   case final Subclass value:
  ///     return ...;
  ///   case final Subclass2 value:
  ///     return ...;
  /// }
  /// ```

  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(AuthPromptState_NeedApiCredentials value)
        needApiCredentials,
    required TResult Function(AuthPromptState_CodeSent value) codeSent,
    required TResult Function(AuthPromptState_NeedPassword value) needPassword,
    required TResult Function(AuthPromptState_Authenticated value)
        authenticated,
  }) {
    final _that = this;
    switch (_that) {
      case AuthPromptState_NeedApiCredentials():
        return needApiCredentials(_that);
      case AuthPromptState_CodeSent():
        return codeSent(_that);
      case AuthPromptState_NeedPassword():
        return needPassword(_that);
      case AuthPromptState_Authenticated():
        return authenticated(_that);
    }
  }

  /// A variant of `map` that fallback to returning `null`.
  ///
  /// It is equivalent to doing:
  /// ```dart
  /// switch (sealedClass) {
  ///   case final Subclass value:
  ///     return ...;
  ///   case _:
  ///     return null;
  /// }
  /// ```

  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(AuthPromptState_NeedApiCredentials value)?
        needApiCredentials,
    TResult? Function(AuthPromptState_CodeSent value)? codeSent,
    TResult? Function(AuthPromptState_NeedPassword value)? needPassword,
    TResult? Function(AuthPromptState_Authenticated value)? authenticated,
  }) {
    final _that = this;
    switch (_that) {
      case AuthPromptState_NeedApiCredentials() when needApiCredentials != null:
        return needApiCredentials(_that);
      case AuthPromptState_CodeSent() when codeSent != null:
        return codeSent(_that);
      case AuthPromptState_NeedPassword() when needPassword != null:
        return needPassword(_that);
      case AuthPromptState_Authenticated() when authenticated != null:
        return authenticated(_that);
      case _:
        return null;
    }
  }

  /// A variant of `when` that fallback to an `orElse` callback.
  ///
  /// It is equivalent to doing:
  /// ```dart
  /// switch (sealedClass) {
  ///   case Subclass(:final field):
  ///     return ...;
  ///   case _:
  ///     return orElse();
  /// }
  /// ```

  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? needApiCredentials,
    TResult Function(String message)? codeSent,
    TResult Function(String? hint)? needPassword,
    TResult Function(AuthUserDto field0)? authenticated,
    required TResult orElse(),
  }) {
    final _that = this;
    switch (_that) {
      case AuthPromptState_NeedApiCredentials() when needApiCredentials != null:
        return needApiCredentials();
      case AuthPromptState_CodeSent() when codeSent != null:
        return codeSent(_that.message);
      case AuthPromptState_NeedPassword() when needPassword != null:
        return needPassword(_that.hint);
      case AuthPromptState_Authenticated() when authenticated != null:
        return authenticated(_that.field0);
      case _:
        return orElse();
    }
  }

  /// A `switch`-like method, using callbacks.
  ///
  /// As opposed to `map`, this offers destructuring.
  /// It is equivalent to doing:
  /// ```dart
  /// switch (sealedClass) {
  ///   case Subclass(:final field):
  ///     return ...;
  ///   case Subclass2(:final field2):
  ///     return ...;
  /// }
  /// ```

  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() needApiCredentials,
    required TResult Function(String message) codeSent,
    required TResult Function(String? hint) needPassword,
    required TResult Function(AuthUserDto field0) authenticated,
  }) {
    final _that = this;
    switch (_that) {
      case AuthPromptState_NeedApiCredentials():
        return needApiCredentials();
      case AuthPromptState_CodeSent():
        return codeSent(_that.message);
      case AuthPromptState_NeedPassword():
        return needPassword(_that.hint);
      case AuthPromptState_Authenticated():
        return authenticated(_that.field0);
    }
  }

  /// A variant of `when` that fallback to returning `null`
  ///
  /// It is equivalent to doing:
  /// ```dart
  /// switch (sealedClass) {
  ///   case Subclass(:final field):
  ///     return ...;
  ///   case _:
  ///     return null;
  /// }
  /// ```

  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? needApiCredentials,
    TResult? Function(String message)? codeSent,
    TResult? Function(String? hint)? needPassword,
    TResult? Function(AuthUserDto field0)? authenticated,
  }) {
    final _that = this;
    switch (_that) {
      case AuthPromptState_NeedApiCredentials() when needApiCredentials != null:
        return needApiCredentials();
      case AuthPromptState_CodeSent() when codeSent != null:
        return codeSent(_that.message);
      case AuthPromptState_NeedPassword() when needPassword != null:
        return needPassword(_that.hint);
      case AuthPromptState_Authenticated() when authenticated != null:
        return authenticated(_that.field0);
      case _:
        return null;
    }
  }
}

/// @nodoc

class AuthPromptState_NeedApiCredentials extends AuthPromptState {
  const AuthPromptState_NeedApiCredentials() : super._();

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is AuthPromptState_NeedApiCredentials);
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  String toString() {
    return 'AuthPromptState.needApiCredentials()';
  }
}

/// @nodoc

class AuthPromptState_CodeSent extends AuthPromptState {
  const AuthPromptState_CodeSent({required this.message}) : super._();

  final String message;

  /// Create a copy of AuthPromptState
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @pragma('vm:prefer-inline')
  $AuthPromptState_CodeSentCopyWith<AuthPromptState_CodeSent> get copyWith =>
      _$AuthPromptState_CodeSentCopyWithImpl<AuthPromptState_CodeSent>(
          this, _$identity);

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is AuthPromptState_CodeSent &&
            (identical(other.message, message) || other.message == message));
  }

  @override
  int get hashCode => Object.hash(runtimeType, message);

  @override
  String toString() {
    return 'AuthPromptState.codeSent(message: $message)';
  }
}

/// @nodoc
abstract mixin class $AuthPromptState_CodeSentCopyWith<$Res>
    implements $AuthPromptStateCopyWith<$Res> {
  factory $AuthPromptState_CodeSentCopyWith(AuthPromptState_CodeSent value,
          $Res Function(AuthPromptState_CodeSent) _then) =
      _$AuthPromptState_CodeSentCopyWithImpl;
  @useResult
  $Res call({String message});
}

/// @nodoc
class _$AuthPromptState_CodeSentCopyWithImpl<$Res>
    implements $AuthPromptState_CodeSentCopyWith<$Res> {
  _$AuthPromptState_CodeSentCopyWithImpl(this._self, this._then);

  final AuthPromptState_CodeSent _self;
  final $Res Function(AuthPromptState_CodeSent) _then;

  /// Create a copy of AuthPromptState
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  $Res call({
    Object? message = null,
  }) {
    return _then(AuthPromptState_CodeSent(
      message: null == message
          ? _self.message
          : message // ignore: cast_nullable_to_non_nullable
              as String,
    ));
  }
}

/// @nodoc

class AuthPromptState_NeedPassword extends AuthPromptState {
  const AuthPromptState_NeedPassword({this.hint}) : super._();

  final String? hint;

  /// Create a copy of AuthPromptState
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @pragma('vm:prefer-inline')
  $AuthPromptState_NeedPasswordCopyWith<AuthPromptState_NeedPassword>
      get copyWith => _$AuthPromptState_NeedPasswordCopyWithImpl<
          AuthPromptState_NeedPassword>(this, _$identity);

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is AuthPromptState_NeedPassword &&
            (identical(other.hint, hint) || other.hint == hint));
  }

  @override
  int get hashCode => Object.hash(runtimeType, hint);

  @override
  String toString() {
    return 'AuthPromptState.needPassword(hint: $hint)';
  }
}

/// @nodoc
abstract mixin class $AuthPromptState_NeedPasswordCopyWith<$Res>
    implements $AuthPromptStateCopyWith<$Res> {
  factory $AuthPromptState_NeedPasswordCopyWith(
          AuthPromptState_NeedPassword value,
          $Res Function(AuthPromptState_NeedPassword) _then) =
      _$AuthPromptState_NeedPasswordCopyWithImpl;
  @useResult
  $Res call({String? hint});
}

/// @nodoc
class _$AuthPromptState_NeedPasswordCopyWithImpl<$Res>
    implements $AuthPromptState_NeedPasswordCopyWith<$Res> {
  _$AuthPromptState_NeedPasswordCopyWithImpl(this._self, this._then);

  final AuthPromptState_NeedPassword _self;
  final $Res Function(AuthPromptState_NeedPassword) _then;

  /// Create a copy of AuthPromptState
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  $Res call({
    Object? hint = freezed,
  }) {
    return _then(AuthPromptState_NeedPassword(
      hint: freezed == hint
          ? _self.hint
          : hint // ignore: cast_nullable_to_non_nullable
              as String?,
    ));
  }
}

/// @nodoc

class AuthPromptState_Authenticated extends AuthPromptState {
  const AuthPromptState_Authenticated(this.field0) : super._();

  final AuthUserDto field0;

  /// Create a copy of AuthPromptState
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @pragma('vm:prefer-inline')
  $AuthPromptState_AuthenticatedCopyWith<AuthPromptState_Authenticated>
      get copyWith => _$AuthPromptState_AuthenticatedCopyWithImpl<
          AuthPromptState_Authenticated>(this, _$identity);

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is AuthPromptState_Authenticated &&
            (identical(other.field0, field0) || other.field0 == field0));
  }

  @override
  int get hashCode => Object.hash(runtimeType, field0);

  @override
  String toString() {
    return 'AuthPromptState.authenticated(field0: $field0)';
  }
}

/// @nodoc
abstract mixin class $AuthPromptState_AuthenticatedCopyWith<$Res>
    implements $AuthPromptStateCopyWith<$Res> {
  factory $AuthPromptState_AuthenticatedCopyWith(
          AuthPromptState_Authenticated value,
          $Res Function(AuthPromptState_Authenticated) _then) =
      _$AuthPromptState_AuthenticatedCopyWithImpl;
  @useResult
  $Res call({AuthUserDto field0});
}

/// @nodoc
class _$AuthPromptState_AuthenticatedCopyWithImpl<$Res>
    implements $AuthPromptState_AuthenticatedCopyWith<$Res> {
  _$AuthPromptState_AuthenticatedCopyWithImpl(this._self, this._then);

  final AuthPromptState_Authenticated _self;
  final $Res Function(AuthPromptState_Authenticated) _then;

  /// Create a copy of AuthPromptState
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  $Res call({
    Object? field0 = null,
  }) {
    return _then(AuthPromptState_Authenticated(
      null == field0
          ? _self.field0
          : field0 // ignore: cast_nullable_to_non_nullable
              as AuthUserDto,
    ));
  }
}

/// @nodoc
mixin _$QrLoginEvent {
  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType && other is QrLoginEvent);
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  String toString() {
    return 'QrLoginEvent()';
  }
}

/// @nodoc
class $QrLoginEventCopyWith<$Res> {
  $QrLoginEventCopyWith(QrLoginEvent _, $Res Function(QrLoginEvent) __);
}

/// Adds pattern-matching-related methods to [QrLoginEvent].
extension QrLoginEventPatterns on QrLoginEvent {
  /// A variant of `map` that fallback to returning `orElse`.
  ///
  /// It is equivalent to doing:
  /// ```dart
  /// switch (sealedClass) {
  ///   case final Subclass value:
  ///     return ...;
  ///   case _:
  ///     return orElse();
  /// }
  /// ```

  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(QrLoginEvent_Token value)? token,
    TResult Function(QrLoginEvent_NeedPassword value)? needPassword,
    TResult Function(QrLoginEvent_Authenticated value)? authenticated,
    TResult Function(QrLoginEvent_Error value)? error,
    required TResult orElse(),
  }) {
    final _that = this;
    switch (_that) {
      case QrLoginEvent_Token() when token != null:
        return token(_that);
      case QrLoginEvent_NeedPassword() when needPassword != null:
        return needPassword(_that);
      case QrLoginEvent_Authenticated() when authenticated != null:
        return authenticated(_that);
      case QrLoginEvent_Error() when error != null:
        return error(_that);
      case _:
        return orElse();
    }
  }

  /// A `switch`-like method, using callbacks.
  ///
  /// Callbacks receives the raw object, upcasted.
  /// It is equivalent to doing:
  /// ```dart
  /// switch (sealedClass) {
  ///   case final Subclass value:
  ///     return ...;
  ///   case final Subclass2 value:
  ///     return ...;
  /// }
  /// ```

  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(QrLoginEvent_Token value) token,
    required TResult Function(QrLoginEvent_NeedPassword value) needPassword,
    required TResult Function(QrLoginEvent_Authenticated value) authenticated,
    required TResult Function(QrLoginEvent_Error value) error,
  }) {
    final _that = this;
    switch (_that) {
      case QrLoginEvent_Token():
        return token(_that);
      case QrLoginEvent_NeedPassword():
        return needPassword(_that);
      case QrLoginEvent_Authenticated():
        return authenticated(_that);
      case QrLoginEvent_Error():
        return error(_that);
    }
  }

  /// A variant of `map` that fallback to returning `null`.
  ///
  /// It is equivalent to doing:
  /// ```dart
  /// switch (sealedClass) {
  ///   case final Subclass value:
  ///     return ...;
  ///   case _:
  ///     return null;
  /// }
  /// ```

  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(QrLoginEvent_Token value)? token,
    TResult? Function(QrLoginEvent_NeedPassword value)? needPassword,
    TResult? Function(QrLoginEvent_Authenticated value)? authenticated,
    TResult? Function(QrLoginEvent_Error value)? error,
  }) {
    final _that = this;
    switch (_that) {
      case QrLoginEvent_Token() when token != null:
        return token(_that);
      case QrLoginEvent_NeedPassword() when needPassword != null:
        return needPassword(_that);
      case QrLoginEvent_Authenticated() when authenticated != null:
        return authenticated(_that);
      case QrLoginEvent_Error() when error != null:
        return error(_that);
      case _:
        return null;
    }
  }

  /// A variant of `when` that fallback to an `orElse` callback.
  ///
  /// It is equivalent to doing:
  /// ```dart
  /// switch (sealedClass) {
  ///   case Subclass(:final field):
  ///     return ...;
  ///   case _:
  ///     return orElse();
  /// }
  /// ```

  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function(String qrUrl, PlatformInt64 expiresUnix)? token,
    TResult Function(String? hint)? needPassword,
    TResult Function(AuthUserDto field0)? authenticated,
    TResult Function(String field0)? error,
    required TResult orElse(),
  }) {
    final _that = this;
    switch (_that) {
      case QrLoginEvent_Token() when token != null:
        return token(_that.qrUrl, _that.expiresUnix);
      case QrLoginEvent_NeedPassword() when needPassword != null:
        return needPassword(_that.hint);
      case QrLoginEvent_Authenticated() when authenticated != null:
        return authenticated(_that.field0);
      case QrLoginEvent_Error() when error != null:
        return error(_that.field0);
      case _:
        return orElse();
    }
  }

  /// A `switch`-like method, using callbacks.
  ///
  /// As opposed to `map`, this offers destructuring.
  /// It is equivalent to doing:
  /// ```dart
  /// switch (sealedClass) {
  ///   case Subclass(:final field):
  ///     return ...;
  ///   case Subclass2(:final field2):
  ///     return ...;
  /// }
  /// ```

  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function(String qrUrl, PlatformInt64 expiresUnix) token,
    required TResult Function(String? hint) needPassword,
    required TResult Function(AuthUserDto field0) authenticated,
    required TResult Function(String field0) error,
  }) {
    final _that = this;
    switch (_that) {
      case QrLoginEvent_Token():
        return token(_that.qrUrl, _that.expiresUnix);
      case QrLoginEvent_NeedPassword():
        return needPassword(_that.hint);
      case QrLoginEvent_Authenticated():
        return authenticated(_that.field0);
      case QrLoginEvent_Error():
        return error(_that.field0);
    }
  }

  /// A variant of `when` that fallback to returning `null`
  ///
  /// It is equivalent to doing:
  /// ```dart
  /// switch (sealedClass) {
  ///   case Subclass(:final field):
  ///     return ...;
  ///   case _:
  ///     return null;
  /// }
  /// ```

  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function(String qrUrl, PlatformInt64 expiresUnix)? token,
    TResult? Function(String? hint)? needPassword,
    TResult? Function(AuthUserDto field0)? authenticated,
    TResult? Function(String field0)? error,
  }) {
    final _that = this;
    switch (_that) {
      case QrLoginEvent_Token() when token != null:
        return token(_that.qrUrl, _that.expiresUnix);
      case QrLoginEvent_NeedPassword() when needPassword != null:
        return needPassword(_that.hint);
      case QrLoginEvent_Authenticated() when authenticated != null:
        return authenticated(_that.field0);
      case QrLoginEvent_Error() when error != null:
        return error(_that.field0);
      case _:
        return null;
    }
  }
}

/// @nodoc

class QrLoginEvent_Token extends QrLoginEvent {
  const QrLoginEvent_Token({required this.qrUrl, required this.expiresUnix})
      : super._();

  final String qrUrl;
  final PlatformInt64 expiresUnix;

  /// Create a copy of QrLoginEvent
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @pragma('vm:prefer-inline')
  $QrLoginEvent_TokenCopyWith<QrLoginEvent_Token> get copyWith =>
      _$QrLoginEvent_TokenCopyWithImpl<QrLoginEvent_Token>(this, _$identity);

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is QrLoginEvent_Token &&
            (identical(other.qrUrl, qrUrl) || other.qrUrl == qrUrl) &&
            (identical(other.expiresUnix, expiresUnix) ||
                other.expiresUnix == expiresUnix));
  }

  @override
  int get hashCode => Object.hash(runtimeType, qrUrl, expiresUnix);

  @override
  String toString() {
    return 'QrLoginEvent.token(qrUrl: $qrUrl, expiresUnix: $expiresUnix)';
  }
}

/// @nodoc
abstract mixin class $QrLoginEvent_TokenCopyWith<$Res>
    implements $QrLoginEventCopyWith<$Res> {
  factory $QrLoginEvent_TokenCopyWith(
          QrLoginEvent_Token value, $Res Function(QrLoginEvent_Token) _then) =
      _$QrLoginEvent_TokenCopyWithImpl;
  @useResult
  $Res call({String qrUrl, PlatformInt64 expiresUnix});
}

/// @nodoc
class _$QrLoginEvent_TokenCopyWithImpl<$Res>
    implements $QrLoginEvent_TokenCopyWith<$Res> {
  _$QrLoginEvent_TokenCopyWithImpl(this._self, this._then);

  final QrLoginEvent_Token _self;
  final $Res Function(QrLoginEvent_Token) _then;

  /// Create a copy of QrLoginEvent
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  $Res call({
    Object? qrUrl = null,
    Object? expiresUnix = null,
  }) {
    return _then(QrLoginEvent_Token(
      qrUrl: null == qrUrl
          ? _self.qrUrl
          : qrUrl // ignore: cast_nullable_to_non_nullable
              as String,
      expiresUnix: null == expiresUnix
          ? _self.expiresUnix
          : expiresUnix // ignore: cast_nullable_to_non_nullable
              as PlatformInt64,
    ));
  }
}

/// @nodoc

class QrLoginEvent_NeedPassword extends QrLoginEvent {
  const QrLoginEvent_NeedPassword({this.hint}) : super._();

  final String? hint;

  /// Create a copy of QrLoginEvent
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @pragma('vm:prefer-inline')
  $QrLoginEvent_NeedPasswordCopyWith<QrLoginEvent_NeedPassword> get copyWith =>
      _$QrLoginEvent_NeedPasswordCopyWithImpl<QrLoginEvent_NeedPassword>(
          this, _$identity);

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is QrLoginEvent_NeedPassword &&
            (identical(other.hint, hint) || other.hint == hint));
  }

  @override
  int get hashCode => Object.hash(runtimeType, hint);

  @override
  String toString() {
    return 'QrLoginEvent.needPassword(hint: $hint)';
  }
}

/// @nodoc
abstract mixin class $QrLoginEvent_NeedPasswordCopyWith<$Res>
    implements $QrLoginEventCopyWith<$Res> {
  factory $QrLoginEvent_NeedPasswordCopyWith(QrLoginEvent_NeedPassword value,
          $Res Function(QrLoginEvent_NeedPassword) _then) =
      _$QrLoginEvent_NeedPasswordCopyWithImpl;
  @useResult
  $Res call({String? hint});
}

/// @nodoc
class _$QrLoginEvent_NeedPasswordCopyWithImpl<$Res>
    implements $QrLoginEvent_NeedPasswordCopyWith<$Res> {
  _$QrLoginEvent_NeedPasswordCopyWithImpl(this._self, this._then);

  final QrLoginEvent_NeedPassword _self;
  final $Res Function(QrLoginEvent_NeedPassword) _then;

  /// Create a copy of QrLoginEvent
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  $Res call({
    Object? hint = freezed,
  }) {
    return _then(QrLoginEvent_NeedPassword(
      hint: freezed == hint
          ? _self.hint
          : hint // ignore: cast_nullable_to_non_nullable
              as String?,
    ));
  }
}

/// @nodoc

class QrLoginEvent_Authenticated extends QrLoginEvent {
  const QrLoginEvent_Authenticated(this.field0) : super._();

  final AuthUserDto field0;

  /// Create a copy of QrLoginEvent
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @pragma('vm:prefer-inline')
  $QrLoginEvent_AuthenticatedCopyWith<QrLoginEvent_Authenticated>
      get copyWith =>
          _$QrLoginEvent_AuthenticatedCopyWithImpl<QrLoginEvent_Authenticated>(
              this, _$identity);

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is QrLoginEvent_Authenticated &&
            (identical(other.field0, field0) || other.field0 == field0));
  }

  @override
  int get hashCode => Object.hash(runtimeType, field0);

  @override
  String toString() {
    return 'QrLoginEvent.authenticated(field0: $field0)';
  }
}

/// @nodoc
abstract mixin class $QrLoginEvent_AuthenticatedCopyWith<$Res>
    implements $QrLoginEventCopyWith<$Res> {
  factory $QrLoginEvent_AuthenticatedCopyWith(QrLoginEvent_Authenticated value,
          $Res Function(QrLoginEvent_Authenticated) _then) =
      _$QrLoginEvent_AuthenticatedCopyWithImpl;
  @useResult
  $Res call({AuthUserDto field0});
}

/// @nodoc
class _$QrLoginEvent_AuthenticatedCopyWithImpl<$Res>
    implements $QrLoginEvent_AuthenticatedCopyWith<$Res> {
  _$QrLoginEvent_AuthenticatedCopyWithImpl(this._self, this._then);

  final QrLoginEvent_Authenticated _self;
  final $Res Function(QrLoginEvent_Authenticated) _then;

  /// Create a copy of QrLoginEvent
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  $Res call({
    Object? field0 = null,
  }) {
    return _then(QrLoginEvent_Authenticated(
      null == field0
          ? _self.field0
          : field0 // ignore: cast_nullable_to_non_nullable
              as AuthUserDto,
    ));
  }
}

/// @nodoc

class QrLoginEvent_Error extends QrLoginEvent {
  const QrLoginEvent_Error(this.field0) : super._();

  final String field0;

  /// Create a copy of QrLoginEvent
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @pragma('vm:prefer-inline')
  $QrLoginEvent_ErrorCopyWith<QrLoginEvent_Error> get copyWith =>
      _$QrLoginEvent_ErrorCopyWithImpl<QrLoginEvent_Error>(this, _$identity);

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is QrLoginEvent_Error &&
            (identical(other.field0, field0) || other.field0 == field0));
  }

  @override
  int get hashCode => Object.hash(runtimeType, field0);

  @override
  String toString() {
    return 'QrLoginEvent.error(field0: $field0)';
  }
}

/// @nodoc
abstract mixin class $QrLoginEvent_ErrorCopyWith<$Res>
    implements $QrLoginEventCopyWith<$Res> {
  factory $QrLoginEvent_ErrorCopyWith(
          QrLoginEvent_Error value, $Res Function(QrLoginEvent_Error) _then) =
      _$QrLoginEvent_ErrorCopyWithImpl;
  @useResult
  $Res call({String field0});
}

/// @nodoc
class _$QrLoginEvent_ErrorCopyWithImpl<$Res>
    implements $QrLoginEvent_ErrorCopyWith<$Res> {
  _$QrLoginEvent_ErrorCopyWithImpl(this._self, this._then);

  final QrLoginEvent_Error _self;
  final $Res Function(QrLoginEvent_Error) _then;

  /// Create a copy of QrLoginEvent
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  $Res call({
    Object? field0 = null,
  }) {
    return _then(QrLoginEvent_Error(
      null == field0
          ? _self.field0
          : field0 // ignore: cast_nullable_to_non_nullable
              as String,
    ));
  }
}

// dart format on
