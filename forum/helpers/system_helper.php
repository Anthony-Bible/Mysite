<?php
/*
 * Redirect To Page
*/
function redirect($page = FALSE, $message = NULL, $message_type = NULL) {
	if (is_string ($page)) {
		$location = $page;
	} else {
		$location = $_SERVER ['SCRIPT_NAME'];
	}

	//Check For Message
	if($message != NULL){
		//Set Message
		$_SESSION['message'] = $message;
	}
	//Check For Type
	if($message_type != NULL){
		//Set Message Type
		$_SESSION['message_type'] = $message_type;
	}

	//Redirect
	header ('Location: '.$location);
	exit;
}

/*
 * Display Message
 */
function displayMessage(){
	if(!empty($_SESSION['message'])) {
		
		//Assign Message Var
		$message = $_SESSION['message'];
			
		if(!empty($_SESSION['message_type'])) {
			//Assign Type Var
			$message_type = $_SESSION['message_type'];
			//Create Output
			if ($message_type == 'error') {
				echo '<div class="alert alert-danger">' . $message . '</div>';
			} else {
				echo '<div class="alert alert-success">' . $message . '</div>';
			}
		}
		//Unset Message
		unset($_SESSION['message'] );
		unset($_SESSION['message_type'] );
	} else {
		echo '';
	}
}

/*
 * Check If User Is Logged In
 */
function isLoggedIn(){
	if(isset($_SESSION['is_logged_in'])){
		return true;
	} else {
		return false;
	}
}

/*
 * Get Logged In User Info
*/
function getUser(){
	$userArray = array();
	$userArray['user_id'] = $_SESSION['user_id'];
	$userArray['username'] = $_SESSION['username'];
	$userArray['name'] = $_SESSION['name'];
	return $userArray;
}
/*
 * Parse a request id (topic, category, user) into a positive int, or null.
 * Postgres rejects non-numeric text for integer columns, where MySQL just
 * returned no rows, so ids are validated before they reach a query.
 */
function requestId($value){
	if (is_int($value)) {
		return $value > 0 ? $value : null;
	}
	if (!is_string($value) || !preg_match('/^[1-9][0-9]{0,8}$/', $value)) {
		return null;
	}
	return (int) $value;
}

/*
 * Plain 503 page for database failures (unreachable, connection limit hit).
 */
function renderUnavailable(){
	if (!headers_sent()) {
		http_response_code(503);
		header('Retry-After: 30');
	}
	echo '<!doctype html><meta charset="utf-8"><title>Forum unavailable</title>'
		. '<style>body{font-family:system-ui;margin:4rem auto;max-width:40rem;padding:0 1rem}</style>'
		. '<h1>Forum is temporarily unavailable</h1>'
		. '<p>The database is unreachable right now. Try again later.</p>';
}
