<?php
/*
 *	Get # of replies per topic
 */
function replyCount($topic_id){
	$db = new Database;
	$db->query('SELECT COUNT(*) FROM replies WHERE topic_id = :topic_id');
	$db->bind(':topic_id', (int) $topic_id);
	return (int) $db->scalar();
}

/*
 *	Get Categories
 */
function getCategories(){
	$db = new Database;
	$db->query('SELECT * FROM categories ORDER BY id');
	
	//Assign Result Set
	$results = $db->resultset();

	return $results;
}

/*
 * User Posts
 */
function userPostCount($user_id){
	$db = new Database;
	$db->query('SELECT (SELECT COUNT(*) FROM topics WHERE user_id = :topic_user_id)
				     + (SELECT COUNT(*) FROM replies WHERE user_id = :reply_user_id)');
	$db->bind(':topic_user_id', (int) $user_id);
	$db->bind(':reply_user_id', (int) $user_id);
	return (int) $db->scalar();
}